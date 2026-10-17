import AVFoundation
import Speech

/// One spoken word with its time in the original recording, in seconds.
struct Word: Codable, Hashable {
    let text: String
    let start: Double
    let end: Double

    /// Lowercase, no punctuation. Used to spot filler words.
    var plain: String {
        text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }
}

/// Languages the subtitles can be made in.
enum SpeechLanguage: String, CaseIterable, Identifiable {
    case english = "en-US"
    case french = "fr-FR"
    case spanish = "es-ES"
    case german = "de-DE"
    case italian = "it-IT"
    case portuguese = "pt-BR"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }

    var title: String {
        switch self {
        case .english: "English"
        case .french: "Français"
        case .spanish: "Español"
        case .german: "Deutsch"
        case .italian: "Italiano"
        case .portuguese: "Português"
        }
    }

    static var saved: SpeechLanguage {
        get {
            if let raw = UserDefaults.standard.string(forKey: "language"), let language = SpeechLanguage(rawValue: raw) {
                return language
            }
            let code = Locale.current.language.languageCode?.identifier ?? "en"
            return allCases.first { $0.rawValue.hasPrefix(code) } ?? .english
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "language") }
    }
}

enum Transcriber {
    enum TranscriberError: LocalizedError {
        case notAllowed
        case unavailable

        var errorDescription: String? {
            switch self {
            case .notAllowed: "Speech recognition is off. Turn it on in Settings > DualFrame to get subtitles."
            case .unavailable: "Speech recognition isn't available for this language right now."
            }
        }
    }

    static func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// Turns the speech in an audio file into words with timings. Runs on the iPhone when it can.
    static func transcribe(audio url: URL, language: SpeechLanguage) async throws -> [Word] {
        guard await requestAccess() else { throw TranscriberError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: language.locale), recognizer.isAvailable else {
            throw TranscriberError.unavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let collector = RecognitionCollector()
        let words = try await withCheckedThrowingContinuation { continuation in
            collector.continuation = continuation
            collector.task = recognizer.recognitionTask(with: request, delegate: collector)
        }
        // Keeps the recognizer and its task alive until the end.
        withExtendedLifetime((collector, recognizer)) {}
        return words
    }

    /// Long files can come back as several finished sentences, so collect them all until the task ends.
    private final class RecognitionCollector: NSObject, SFSpeechRecognitionTaskDelegate {
        var continuation: CheckedContinuation<[Word], Error>?
        var task: SFSpeechRecognitionTask?
        private var words: [Word] = []

        func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishRecognition result: SFSpeechRecognitionResult) {
            words += result.bestTranscription.segments.map {
                Word(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
            }
        }

        func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishSuccessfully successfully: Bool) {
            guard let continuation else { return }
            self.continuation = nil
            // "No speech detected" (code 1110) is not a failure: the video just has no words.
            if successfully || !words.isEmpty || (task.error as NSError?)?.code == 1110 {
                continuation.resume(returning: words.sorted { $0.start < $1.start })
            } else {
                continuation.resume(throwing: task.error ?? TranscriberError.unavailable)
            }
        }
    }
}

enum AudioTools {
    /// Copies the sound of a video into a small audio file (for speech recognition).
    static func extractAudio(from video: URL) async throws -> URL {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: video)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw DualRecorder.RecorderError.writeFailed
        }
        export.outputURL = output
        export.outputFileType = .m4a
        await withCheckedContinuation { continuation in
            export.exportAsynchronously { continuation.resume() }
        }
        guard export.status == .completed else { throw export.error ?? DualRecorder.RecorderError.writeFailed }
        return output
    }

    /// Finds where someone is talking by loudness. Used when there are no words to go by.
    static func loudRanges(in audio: URL) async throws -> [ClosedRange<Double>] {
        let asset = AVURLAsset(url: audio)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 16_000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? DualRecorder.RecorderError.writeFailed }

        // Loudness of every 20 ms window, in decibels.
        let window = Int(sampleRate * 0.02)
        var levels: [Float] = []
        var sum: Float = 0
        var count = 0
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            let length = CMBlockBufferGetDataLength(block)
            guard length >= MemoryLayout<Float>.size else { continue }
            var samples = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            samples.withUnsafeMutableBytes { bytes in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            for sample in samples {
                sum += sample * sample
                count += 1
                if count == window {
                    levels.append(10 * log10(max(sum / Float(window), 1e-10)))
                    sum = 0
                    count = 0
                }
            }
        }
        guard !levels.isEmpty else { return [] }

        // Anything 12 dB above the quiet background counts as talking.
        let quiet = levels.sorted()[levels.count / 10]
        let threshold = max(quiet + 12, -55)
        var ranges: [ClosedRange<Double>] = []
        var startIndex: Int?
        for (index, level) in levels.enumerated() {
            if level >= threshold {
                if startIndex == nil { startIndex = index }
            } else if let start = startIndex {
                ranges.append(Double(start) * 0.02...Double(index) * 0.02)
                startIndex = nil
            }
        }
        if let start = startIndex {
            ranges.append(Double(start) * 0.02...Double(levels.count) * 0.02)
        }
        return ranges.filter { $0.upperBound - $0.lowerBound >= 0.12 }
    }
}

/// How hard to cut pauses.
enum CutMode: String, CaseIterable, Identifiable {
    case off, natural, tight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .natural: "Natural"
        case .tight: "Tight"
        }
    }

    /// Pauses longer than this are cut out.
    var longestPause: Double {
        switch self {
        case .off: .infinity
        case .natural: 0.6
        case .tight: 0.3
        }
    }

    /// Breathing room kept before and after each word.
    var padding: Double {
        switch self {
        case .off: 0
        case .natural: 0.15
        case .tight: 0.08
        }
    }
}

enum Cutter {
    /// Sounds that are hesitations, not words, in the supported languages.
    static let fillers: Set<String> = ["um", "uh", "uhm", "umm", "erm", "er", "hmm", "mm", "mhm", "ah", "euh", "heu", "bah", "eh", "ehm", "äh", "ähm"]

    /// The parts of the recording to keep, in original seconds.
    /// Untranscribed sounds between words (most "um"s and "uh"s) fall in the gaps and get cut too.
    static func keepRanges(words: [Word], loudRanges: [ClosedRange<Double>], duration: Double, mode: CutMode) -> [ClosedRange<Double>] {
        guard mode != .off, duration > 0 else { return [0...max(duration, 0.1)] }
        let spoken = words.filter { !fillers.contains($0.plain) && $0.end > $0.start }
        let speech = spoken.isEmpty ? loudRanges : spoken.map { $0.start...$0.end }
        guard !speech.isEmpty else { return [0...duration] }

        var result: [ClosedRange<Double>] = []
        for range in speech.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let lower = max(0, range.lowerBound - mode.padding)
            let upper = min(duration, range.upperBound + mode.padding)
            guard upper > lower else { continue }
            let padded = lower...upper
            if let last = result.last, padded.lowerBound - last.upperBound <= mode.longestPause {
                result[result.count - 1] = last.lowerBound...max(last.upperBound, padded.upperBound)
            } else {
                result.append(padded)
            }
        }
        return result
    }

    /// Where a moment of the original recording lands in the edited video, or nil if it was cut.
    static func editedTime(_ time: Double, in keep: [ClosedRange<Double>]) -> Double? {
        var offset = 0.0
        for range in keep {
            if range.contains(time) { return offset + time - range.lowerBound }
            offset += range.upperBound - range.lowerBound
        }
        return nil
    }

    static func totalLength(_ keep: [ClosedRange<Double>]) -> Double {
        keep.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }
}
