import Combine
import Foundation
import Photos

/// Everything the editor does with one take: listen, suggest hooks, cut, add text, export.
@MainActor
final class EditSession: ObservableObject {
    enum Phase: Equatable {
        case analyzing(String)
        case ready
        case exporting(Double)
        case done
        case failed(String)
    }

    let take: Take

    @Published private(set) var phase: Phase = .analyzing("Getting ready…")
    @Published private(set) var words: [Word] = []
    @Published private(set) var duration: Double = 0
    @Published private(set) var hookIdeas: [String] = []
    @Published private(set) var isWritingHooks = false
    @Published private(set) var exportedURLs: [URL] = []
    @Published private(set) var savedToPhotos = false
    /// A warning that doesn't stop the edit, like speech recognition being off.
    @Published private(set) var note: String?

    @Published var cutMode: CutMode = .natural
    @Published var captionsOn = true
    @Published var hookOn = true
    @Published var hookText = ""
    @Published var style: CaptionStyle = .saved {
        didSet { CaptionStyle.saved = style }
    }
    @Published var language: SpeechLanguage = .saved {
        didSet {
            guard language != oldValue else { return }
            SpeechLanguage.saved = language
            Task { await analyze(force: true) }
        }
    }

    private var loudRanges: [ClosedRange<Double>] = []

    private struct SavedWords: Codable {
        let language: String
        let words: [Word]
    }

    init(take: Take) {
        self.take = take
    }

    var isBusy: Bool {
        switch phase {
        case .analyzing, .exporting: true
        case .ready, .done, .failed: false
        }
    }

    var isExporting: Bool {
        if case .exporting = phase { return true }
        return false
    }

    var keep: [ClosedRange<Double>] {
        Cutter.keepRanges(words: words, loudRanges: loudRanges, duration: duration, mode: cutMode)
    }

    var removedSeconds: Double { max(0, duration - Cutter.totalLength(keep)) }

    var sourceURL: URL {
        FileManager.default.fileExists(atPath: take.horizontalURL.path) ? take.horizontalURL : take.verticalURL
    }

    func analyze(force: Bool = false) async {
        phase = .analyzing("Getting ready…")
        note = nil
        duration = await TakeStore.duration(of: sourceURL)

        if !force,
           let data = try? Data(contentsOf: take.wordsURL),
           let saved = try? JSONDecoder().decode(SavedWords.self, from: data),
           saved.language == language.rawValue {
            words = saved.words
        } else {
            phase = .analyzing("Listening to your video…")
            words = []
            do {
                let audio = try await AudioTools.extractAudio(from: sourceURL)
                defer { try? FileManager.default.removeItem(at: audio) }
                loudRanges = (try? await AudioTools.loudRanges(in: audio)) ?? []
                do {
                    words = try await Transcriber.transcribe(audio: audio, language: language)
                    if let data = try? JSONEncoder().encode(SavedWords(language: language.rawValue, words: words)) {
                        try? data.write(to: take.wordsURL)
                    }
                } catch {
                    note = "\(error.localizedDescription) Pauses are still cut by sound level."
                }
            } catch {
                note = "Could not read the sound of this video."
            }
        }

        if words.isEmpty && loudRanges.isEmpty, let audio = try? await AudioTools.extractAudio(from: sourceURL) {
            loudRanges = (try? await AudioTools.loudRanges(in: audio)) ?? []
            try? FileManager.default.removeItem(at: audio)
        }
        if words.isEmpty { captionsOn = false }

        phase = .analyzing("Writing hook ideas…")
        await newHookIdeas()
        if hookText.isEmpty { hookText = hookIdeas.first ?? "" }
        phase = .ready
    }

    func newHookIdeas() async {
        isWritingHooks = true
        let ideas = await HookWriter.suggestions(for: words, language: language)
        // Keep fresh ideas first, without repeating the ones already shown.
        hookIdeas = ideas.filter { !hookIdeas.contains($0) } + hookIdeas.filter { !ideas.contains($0) }
        hookIdeas = Array(hookIdeas.prefix(6))
        isWritingHooks = false
    }

    /// Makes the vertical and horizontal videos and saves both to Photos.
    func makeVideos() async {
        let targets = [(vertical: true, url: take.verticalURL), (vertical: false, url: take.horizontalURL)]
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
        let keep = keep
        let hook = hookOn ? hookText : nil
        savedToPhotos = false
        exportedURLs = []
        phase = .exporting(0)

        var outputs: [URL] = []
        for (index, target) in targets.enumerated() {
            let output = take.folder.appendingPathComponent(target.vertical ? "final-vertical.mov" : "final-horizontal.mov")
            do {
                try await VideoComposer.export(source: target.url, keep: keep, words: words, captions: captionsOn,
                                               hook: hook, style: style, to: output) { progress in
                    Task { @MainActor in
                        self.phase = .exporting((Double(index) + Double(progress)) / Double(targets.count))
                    }
                }
                outputs.append(output)
            } catch {
                phase = .failed(error.localizedDescription)
                return
            }
        }

        exportedURLs = outputs
        savedToPhotos = await Self.saveToPhotos(outputs)
        if !savedToPhotos {
            note = "Photos access is off, so the videos weren't saved there. Use Share instead, or turn it on in Settings > DualFrame."
        }
        phase = .done
    }

    private static func saveToPhotos(_ urls: [URL]) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for url in urls {
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
                }
            }
            return true
        } catch {
            return false
        }
    }
}
