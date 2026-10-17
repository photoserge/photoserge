import AVFoundation
import Combine
import CoreImage
import UIKit

/// Runs the camera and records one sensor feed into a horizontal and a vertical file at once.
final class CameraController: NSObject, ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var isRecording = false
    @Published private(set) var isFinishing = false
    @Published private(set) var elapsed: TimeInterval = 0
    /// Degrees to rotate the sensor image upright: 90 = phone vertical, 0 or 180 = phone horizontal.
    @Published private(set) var captureAngle: CGFloat = 90
    /// Angle frozen at the start of a recording, so the guides don't flip mid-take.
    @Published private(set) var lockedAngle: CGFloat?
    /// Camera frame size in the sensor's native landscape orientation.
    @Published private(set) var sourceSize = CGSize(width: 4032, height: 3024)
    @Published private(set) var position: AVCaptureDevice.Position = .front
    @Published var quality: RecordingQuality {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "quality") }
    }
    /// Set when a recording is finished and ready to edit.
    @Published var finishedTake: Take?
    @Published var alertMessage: String?

    var guideAngle: CGFloat { lockedAngle ?? captureAngle }

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "dualframe.session")
    private let dataQueue = DispatchQueue(label: "dualframe.data", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var videoInput: AVCaptureDeviceInput?
    private var isConfigured = false
    private var hasAudio = false
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var angleObservation: NSKeyValueObservation?
    private var timer: Timer?
    private var recordingStart = Date()
    private var recordingFolder: URL?

    // Only touched on dataQueue.
    private var recorder: DualRecorder?

    override init() {
        quality = RecordingQuality(rawValue: UserDefaults.standard.string(forKey: "quality") ?? "") ?? .smart
        super.init()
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
            let position = await MainActor.run { self.position }
            sessionQueue.async { [self] in
                if !isConfigured {
                    configureAudio(enabled: audioAllowed)
                    isConfigured = configureCamera(position: position)
                }
                if isConfigured && !session.isRunning { session.startRunning() }
                let running = session.isRunning
                DispatchQueue.main.async { self.isRunning = running }
            }
        }
    }

    /// Turns the camera off while editing, so the phone stays cool.
    func stop() {
        guard !isRecording else { return }
        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
            DispatchQueue.main.async { self.isRunning = false }
        }
    }

    /// Switches between the selfie camera (walk and talk) and the back camera.
    func switchCamera() {
        guard isConfigured, !isRecording, !isFinishing else { return }
        let newPosition: AVCaptureDevice.Position = position == .front ? .back : .front
        sessionQueue.async { [self] in
            if configureCamera(position: newPosition) {
                DispatchQueue.main.async { self.position = newPosition }
            }
        }
    }

    private func configureAudio(enabled: Bool) {
        guard enabled,
              let mic = AVCaptureDevice.default(for: .audio),
              let micInput = try? AVCaptureDeviceInput(device: mic) else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(micInput), session.canAddOutput(audioOutput) else { return }
        session.addInput(micInput)
        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        session.addOutput(audioOutput)
        hasAudio = true
    }

    /// Returns false if this camera can't record 4K wide video.
    private func configureCamera(position: AVCaptureDevice.Position) -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let format = Self.bestFormat(for: device) else {
            show(position == .front
                 ? "The selfie camera on this iPhone can't record 4K video."
                 : "This iPhone can't record 4K video.")
            return false
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if let videoInput { session.removeInput(videoInput) }
            guard session.canAddInput(input) else {
                if let videoInput { session.addInput(videoInput) }
                throw DualRecorder.RecorderError.setupFailed
            }
            session.addInput(input)
            videoInput = input

            if !session.outputs.contains(videoOutput) {
                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
                guard session.canAddOutput(videoOutput) else { throw DualRecorder.RecorderError.setupFailed }
                session.addOutput(videoOutput)
            }
            let pixelFormat = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat)]

            try device.lockForConfiguration()
            device.activeFormat = format
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            device.unlockForConfiguration()

            if let connection = videoOutput.connection(with: .video) {
                if connection.isVideoStabilizationSupported {
                    connection.preferredVideoStabilizationMode = .standard
                }
                // Saved videos show the real world (text reads correctly). Only the preview is mirrored.
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
            }
        } catch {
            show("Could not start the camera: \(error.localizedDescription)")
            return false
        }

        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let size = CGSize(width: CGFloat(dimensions.width), height: CGFloat(dimensions.height))

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        angleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            DispatchQueue.main.async { self?.captureAngle = angle }
        }
        rotationCoordinator = coordinator
        DispatchQueue.main.async { self.sourceSize = size }
        return true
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
            guard d.width >= 3840, d.width > d.height, Int(d.width) * Int(d.height) <= maxPixels else { return false }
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
        guard isRunning, !isRecording, !isFinishing else { return }
        let angle = captureAngle
        let size = sourceSize
        let quality = quality
        let folder = TakeStore.newTakeFolder()
        let audioSettings = hasAudio ? audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any] : nil

        isRecording = true
        lockedAngle = angle
        elapsed = 0
        recordingStart = Date()
        recordingFolder = folder
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.elapsed = Date().timeIntervalSince(self.recordingStart)
        }
        UIApplication.shared.isIdleTimerDisabled = true

        dataQueue.async { [self] in
            do {
                recorder = try DualRecorder(sourceSize: size, captureAngle: angle, quality: quality, folder: folder,
                                            audioSettings: audioSettings, context: ciContext)
            } catch {
                DispatchQueue.main.async {
                    self.resetRecordingState()
                    try? FileManager.default.removeItem(at: folder)
                    self.alertMessage = error.localizedDescription
                }
            }
        }
    }

    func stopRecording() {
        guard isRecording, let folder = recordingFolder else { return }
        resetRecordingState()
        isFinishing = true

        dataQueue.async { [self] in
            guard let finished = recorder else {
                DispatchQueue.main.async { self.isFinishing = false }
                return
            }
            recorder = nil
            finished.finish { result in
                self.isFinishing = false
                switch result {
                case .success:
                    self.finishedTake = Take(folder: folder, date: Date())
                case .failure(let error):
                    try? FileManager.default.removeItem(at: folder)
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

    private func show(_ message: String) {
        DispatchQueue.main.async { self.alertMessage = message }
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
