import AVFoundation
import CoreImage

/// How sharp each of the two files is. "HD" means 1080p.
enum RecordingQuality: String, CaseIterable, Identifiable {
    /// Both files 4K. The second one is enlarged from a smaller crop.
    case max
    /// The full-quality file in 4K, the other in 1080p (no enlarging, smaller files, cooler phone).
    case smart
    /// Both files 1080p.
    case light

    var id: String { rawValue }

    var title: String {
        switch self {
        case .max: "4K + 4K"
        case .smart: "4K + HD"
        case .light: "HD + HD"
        }
    }

    var longSideIs4K: Bool { self != .light }
    var shortSideIs4K: Bool { self == .max }
}

/// Takes every camera frame and writes two crops of it into two movie files at the same time:
/// one horizontal 16:9 file (YouTube) and one vertical 9:16 file (Instagram).
///
/// The sensor delivers frames in its native landscape orientation. We cut:
/// - a 16:9 band across the sensor's long side (full quality), and
/// - a 9:16 band across the sensor's short side (smaller, so enlarged when recorded in 4K).
/// How the phone is held decides which band is horizontal and which is vertical;
/// the rotation is stored as file metadata, so no pixels are rotated.
///
/// Not thread safe: call everything from the same serial queue.
final class DualRecorder {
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
        let url: URL
        let crop: CGRect
        let size: CGSize
        let writer: AVAssetWriter
        let videoInput: AVAssetWriterInput
        let audioInput: AVAssetWriterInput?
        let adaptor: AVAssetWriterInputPixelBufferAdaptor

        init(url: URL, crop: CGRect, size: CGSize,
             transform: CGAffineTransform, audioSettings: [String: Any]?) throws {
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
                    AVVideoAverageBitRateKey: size.width * size.height >= 3840 * 2160 ? 30_000_000 : 12_000_000,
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
    ///   - folder: where `horizontal.mov` and `vertical.mov` are written.
    init(sourceSize: CGSize, captureAngle: CGFloat, quality: RecordingQuality, folder: URL,
         audioSettings: [String: Any]?, context: CIContext) throws {
        self.context = context

        let longSideCrop = Self.centeredRect(width: sourceSize.width, height: sourceSize.width * 9 / 16, in: sourceSize)
        let shortSideCrop = Self.centeredRect(width: sourceSize.height * 9 / 16, height: sourceSize.height, in: sourceSize)
        let phoneIsVertical = Int(captureAngle.rounded()) % 180 != 0
        let transform = CGAffineTransform(rotationAngle: captureAngle * .pi / 180)

        let longURL = folder.appendingPathComponent(phoneIsVertical ? "vertical.mov" : "horizontal.mov")
        let shortURL = folder.appendingPathComponent(phoneIsVertical ? "horizontal.mov" : "vertical.mov")
        let longSize = quality.longSideIs4K ? CGSize(width: 3840, height: 2160) : CGSize(width: 1920, height: 1080)
        let shortSize = quality.shortSideIs4K ? CGSize(width: 2160, height: 3840) : CGSize(width: 1080, height: 1920)
        tracks = [
            try Track(url: longURL, crop: longSideCrop, size: longSize, transform: transform, audioSettings: audioSettings),
            try Track(url: shortURL, crop: shortSideCrop, size: shortSize, transform: transform, audioSettings: audioSettings),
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

        let allTracks = tracks
        group.notify(queue: .main) {
            let written = allTracks.filter { $0.writer.status == .completed }.map(\.url)
            if written.isEmpty {
                let error = allTracks.compactMap { $0.writer.error }.first ?? RecorderError.writeFailed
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
