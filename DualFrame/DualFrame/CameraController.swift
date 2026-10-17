import AVFoundation
import CoreImage
import Photos
import UIKit

/// Runs the back camera and records one sensor feed into a YouTube file and an Instagram file at once.
final class CameraController: NSObject, ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var isSaving = false
    @Published private(set) var elapsed: TimeInterval = 0
    /// Degrees to rotate the sensor image upright: 90 = phone vertical, 0 or 180 = phone horizontal.
    @Published private(set) var captureAngle: CGFloat = 90
    /// Angle frozen at the start of a recording, so the guides don't flip mid-take.
    @Published private(set) var lockedAngle: CGFloat?
    /// Camera frame size in the sensor's native landscape orientation.
    @Published private(set) var sourceSize = CGSize(width: 4032, height: 3024)
    @Published var banner: String?
    @Published var alertMessage: String?

    var guideAngle: CGFloat { lockedAngle ?? captureAngle }

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "dualframe.session")
    private let dataQueue = DispatchQueue(label: "dualframe.data", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var isConfigured = false
    private var hasAudio = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var angleObservation: NSKeyValueObservation?
    private var timer: Timer?
    private var recordingStart = Date()

    // Only touched on dataQueue.
    private var recorder: DualRecorder?

    override init() {
        super.init()
        removeLeftoverFiles()
        NotificationCenter.default.addObserver(self, selector: #selector(sessionStopped),
                                               name: AVCaptureSession.wasInterruptedNotification, object: session)
        NotificationCenter.default.addObserver(self, selector: #selector(sessionStopped),
                                               name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    // MARK: - Camera

    func start() {
        Task {
            let videoAllowed = await AVCaptureDevice.requestAccess(for: .video)
            let audioAllowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard videoAllowed else {
                show("Camera access is off. Turn it on in Settings > DualFrame.")
                return
            }
            sessionQueue.async { [self] in
                if !isConfigured { configure(withAudio: audioAllowed) }
                if isConfigured && !session.isRunning { session.startRunning() }
                let running = session.isRunning
                DispatchQueue.main.async { self.isRunning = running }
            }
        }
    }

    private func configure(withAudio: Bool) {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let format = Self.bestFormat(for: device) else {
            show("This iPhone can't record 4K video.")
            return
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else { throw DualRecorder.RecorderError.setupFailed }
            session.addInput(input)

            if withAudio,
               let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(micInput), session.canAddOutput(audioOutput) {
                session.addInput(micInput)
                audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
                session.addOutput(audioOutput)
                hasAudio = true
            }

            let pixelFormat = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat)]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
            guard session.canAddOutput(videoOutput) else { throw DualRecorder.RecorderError.setupFailed }
            session.addOutput(videoOutput)

            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()

            if let connection = videoOutput.connection(with: .video), connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = .standard
            }
        } catch {
            show("Could not start the camera: \(error.localizedDescription)")
            return
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let size = CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height))

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        angleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            DispatchQueue.main.async { self?.captureAngle = angle }
        }
        rotationCoordinator = coordinator
        isConfigured = true
        DispatchQueue.main.async { self.sourceSize = size }
    }

    /// Picks the format with the most sensor height that still records at least 4K wide at 30 fps.
    /// On most recent iPhones that is the full 4:3 sensor (4032x3024), which leaves room for the vertical crop.
    private static func bestFormat(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let maxPixels = 4224 * 3168
        let candidates = device.formats.filter { format in
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            guard subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    || subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else { return false }
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard d.width >= 3840, Int(d.width) * Int(d.height) <= maxPixels else { return false }
            return format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 && $0.minFrameRate <= 30 }
        }
        func score(_ format: AVCaptureDevice.Format) -> Int {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let fullRange = CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            return Int(d.height) * 10 + (fullRange ? 1 : 0)
        }
        return candidates.max { score($0) < score($1) }
    }

    // MARK: - Recording

    func toggleRecording() {
        isRecording ? stopRecording() : startRecording()
    }

    func startRecording() {
        guard isRunning, !isRecording, !isSaving else { return }
        let angle = captureAngle
        let size = sourceSize
        let audioSettings = hasAudio ? audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any] : nil

        isRecording = true
        lockedAngle = angle
        elapsed = 0
        recordingStart = Date()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.elapsed = Date().timeIntervalSince(self.recordingStart)
        }
        UIApplication.shared.isIdleTimerDisabled = true

        dataQueue.async { [self] in
            do {
                recorder = try DualRecorder(sourceSize: size, captureAngle: angle,
                                            audioSettings: audioSettings, context: ciContext)
            } catch {
                DispatchQueue.main.async {
                    self.resetRecordingState()
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        resetRecordingState()
        isSaving = true

        dataQueue.async { [self] in
            guard let finished = recorder else {
                DispatchQueue.main.async { self.isSaving = false }
                return
            }
            recorder = nil
            finished.finish { result in
                switch result {
                case .success(let urls):
                    self.saveToPhotos(urls)
                case .failure(let error):
                    self.isSaving = false
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func resetRecordingState() {
        isRecording = false
        lockedAngle = nil
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    @objc private func sessionStopped(_ notification: Notification) {
        DispatchQueue.main.async { self.stopRecording() }
    }

    private func saveToPhotos(_ urls: [URL]) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.finishSaving(error: "Photos access is off. Turn it on in Settings > DualFrame so videos can be saved.")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for url in urls {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
                }
            }) { success, error in
                if success {
                    self.finishSaving(banner: urls.count == 2
                                      ? "Saved to Photos: YouTube + Instagram"
                                      : "Saved to Photos (only one version could be saved)")
                } else {
                    self.finishSaving(error: "Could not save to Photos: \(error?.localizedDescription ?? "unknown error")")
                }
            }
        }
    }

    private func finishSaving(banner: String? = nil, error: String? = nil) {
        DispatchQueue.main.async {
            self.isSaving = false
            self.alertMessage = error
            guard let banner else { return }
            self.banner = banner
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                if self.banner == banner { self.banner = nil }
            }
        }
    }

    private func show(_ message: String) {
        DispatchQueue.main.async { self.alertMessage = message }
    }

    private func removeLeftoverFiles() {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("DualFrame-") {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let recorder else { return }
        if output === videoOutput {
            recorder.appendVideo(sampleBuffer)
        } else {
            recorder.appendAudio(sampleBuffer)
        }
    }
}
