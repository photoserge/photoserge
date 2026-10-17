import AVFoundation
import CoreImage

/// Takes every camera frame and writes two crops of it into two movie files at the same time:
/// one horizontal 16:9 file (YouTube) and one vertical 9:16 file (Instagram).
///
/// The sensor delivers frames in its native landscape orientation. We cut:
/// - a 16:9 band across the sensor's long side (encoded at 3840x2160), and
/// - a 9:16 band across the sensor's short side (encoded at 2160x3840).
/// How the phone is held decides which band is "YouTube" and which is "Instagram";
/// the rotation is stored as file metadata, so no pixels are rotated.
///
/// Not thread safe: call everything from the same serial queue.
final class DualRecorder {
    enum Platform: String {
        case youtube = "YouTube"
        case instagram = "Instagram"
    }

    enum RecorderError: LocalizedError {
        case setupFailed
        case noFrames
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .setupFailed: return "Could not start recording."
            case .noFrames: return "Nothing was recorded. Try again."
            case .writeFailed: return "Recording failed while saving."
            }
        }
    }

    private final class Track {
        let platform: Platform
        let url: URL
        let crop: CGRect
        let size: CGSize
        let writer: AVAssetWriter
        let videoInput: AVAssetWriterInput
        let audioInput: AVAssetWriterInput?
        let adaptor: AVAssetWriterInputPixelBufferAdaptor

        init(platform: Platform, url: URL, crop: CGRect, size: CGSize,
             transform: CGAffineTransform, audioSettings: [String: Any]?) throws {
            self.platform = platform
            self.url = url
            self.crop = crop
            self.size = size

            writer = try AVAssetWriter(outputURL: url, fileType: .mov)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: 30_000_000,
                    AVVideoExpectedSourceFrameRateKey: 30,
                    AVVideoMaxKeyFrameIntervalDurationKey: 1,
                ],
            ]
            videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            videoInput.expectsMediaDataInRealTime = true
            videoInput.transform = transform
            adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: videoInput,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(size.width),
                    kCVPixelBufferHeightKey as String: Int(size.height),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                ])
            guard writer.canAdd(videoInput) else { throw RecorderError.setupFailed }
            writer.add(videoInput)

            var audio: AVAssetWriterInput?
            if let audioSettings {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                input.expectsMediaDataInRealTime = true
                if writer.canAdd(input) {
                    writer.add(input)
                    audio = input
                }
            }
            audioInput = audio

            guard writer.startWriting() else { throw writer.error ?? RecorderError.setupFailed }
        }
    }

    private let tracks: [Track]
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!
    private var startTime: CMTime?
    private var lastVideoTime = CMTime.zero
    private let frameDuration = CMTime(value: 1, timescale: 30)

    /// - Parameters:
    ///   - sourceSize: camera frame size in the sensor's native landscape orientation.
    ///   - captureAngle: degrees to rotate the sensor image upright (90 = phone vertical).
    init(sourceSize: CGSize, captureAngle: CGFloat, audioSettings: [String: Any]?, context: CIContext) throws {
        self.context = context

        let longSideCrop = Self.centeredRect(width: sourceSize.width, height: sourceSize.width * 9 / 16, in: sourceSize)
        let shortSideCrop = Self.centeredRect(width: sourceSize.height * 9 / 16, height: sourceSize.height, in: sourceSize)
        let phoneIsVertical = Int(captureAngle.rounded()) % 180 != 0
        let transform = CGAffineTransform(rotationAngle: captureAngle * .pi / 180)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        func url(_ platform: Platform) -> URL {
            FileManager.default.temporaryDirectory
                .appendingPathComponent("DualFrame-\(stamp)-\(platform.rawValue).mov")
        }

        let longPlatform: Platform = phoneIsVertical ? .instagram : .youtube
        let shortPlatform: Platform = phoneIsVertical ? .youtube : .instagram
        tracks = [
            try Track(platform: longPlatform, url: url(longPlatform), crop: longSideCrop,
                      size: CGSize(width: 3840, height: 2160), transform: transform, audioSettings: audioSettings),
            try Track(platform: shortPlatform, url: url(shortPlatform), crop: shortSideCrop,
                      size: CGSize(width: 2160, height: 3840), transform: transform, audioSettings: audioSettings),
        ]
    }

    func appendVideo(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if startTime == nil {
            startTime = time
            tracks.forEach { $0.writer.startSession(atSourceTime: time) }
        }

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        for track in tracks where track.writer.status == .writing && track.videoInput.isReadyForMoreMediaData {
            guard let pool = track.adaptor.pixelBufferPool else { continue }
            var output: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess, let output else { continue }

            let scaleX = track.size.width / track.crop.width
            let scaleY = track.size.height / track.crop.height
            let bounds = CGRect(origin: .zero, size: track.size)
            let framed = image
                .transformed(by: CGAffineTransform(translationX: -track.crop.minX, y: -track.crop.minY)
                    .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY)))
                .cropped(to: bounds)
            context.render(framed, to: output, bounds: bounds, colorSpace: colorSpace)
            track.adaptor.append(output, withPresentationTime: time)
        }
        lastVideoTime = time
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let startTime, CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= startTime else { return }
        for track in tracks {
            guard let input = track.audioInput, track.writer.status == .writing, input.isReadyForMoreMediaData else { continue }
            input.append(sampleBuffer)
        }
    }

    /// Finishes both files. Calls back on the main queue with the files that were written.
    func finish(completion: @escaping (Result<[URL], Error>) -> Void) {
        guard startTime != nil else {
            tracks.forEach { $0.writer.cancelWriting() }
            DispatchQueue.main.async { completion(.failure(RecorderError.noFrames)) }
            return
        }

        let group = DispatchGroup()
        for track in tracks where track.writer.status == .writing {
            track.writer.endSession(atSourceTime: lastVideoTime + frameDuration)
            track.videoInput.markAsFinished()
            track.audioInput?.markAsFinished()
            group.enter()
            track.writer.finishWriting { group.leave() }
        }

        let tracks = tracks
        group.notify(queue: .main) {
            let written = tracks.filter { $0.writer.status == .completed }.map(\.url)
            if written.isEmpty {
                let error = tracks.compactMap { $0.writer.error }.first ?? RecorderError.writeFailed
                completion(.failure(error))
            } else {
                completion(.success(written))
            }
        }
    }

    /// A centered rectangle with even pixel dimensions (video encoders want even sizes).
    private static func centeredRect(width: CGFloat, height: CGFloat, in size: CGSize) -> CGRect {
        let w = min(size.width, (width / 2).rounded(.down) * 2)
        let h = min(size.height, (height / 2).rounded(.down) * 2)
        return CGRect(x: ((size.width - w) / 2).rounded(.down), y: ((size.height - h) / 2).rounded(.down), width: w, height: h)
    }
}
