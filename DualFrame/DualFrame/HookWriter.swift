import Foundation
import FoundationModels

/// Writes short, punchy titles for the first 3 seconds of a video.
/// Uses Apple's on-device AI when the iPhone has Apple Intelligence (free, private, works offline).
enum HookWriter {
    static func suggestions(for words: [Word], language: SpeechLanguage) async -> [String] {
        let transcript = words.map(\.text).joined(separator: " ")
        guard !transcript.isEmpty else { return fallback(transcript: transcript, language: language) }

        if case .available = SystemLanguageModel.default.availability {
            let session = LanguageModelSession(instructions: """
                You write hooks: the big title shown during the first 3 seconds of a short social media video. \
                A great hook creates curiosity, names a clear benefit, or calls out a mistake. \
                Rules: at most 7 words, no hashtags, no emojis, no quotes, no numbering. \
                Write in the same language as the transcript (\(language.title)).
                """)
            let prompt = """
                Write 4 different hooks for this video, one per line.

                Transcript:
                \(String(transcript.prefix(2500)))
                """
            if let response = try? await session.respond(to: prompt) {
                let hooks = response.content
                    .split(whereSeparator: \.isNewline)
                    .map { clean(String($0)) }
                    .filter { !$0.isEmpty }
                if !hooks.isEmpty { return Array(hooks.prefix(4)) }
            }
        }
        return fallback(transcript: transcript, language: language)
    }

    /// Without Apple Intelligence: the first sentence, plus proven hook patterns.
    private static func fallback(transcript: String, language: SpeechLanguage) -> [String] {
        var hooks: [String] = []
        let firstSentence = transcript
            .split(whereSeparator: { ".?!".contains($0) })
            .first
            .map { $0.split(separator: " ").prefix(7).joined(separator: " ") }
        if let firstSentence, !firstSentence.isEmpty { hooks.append(clean(firstSentence)) }
        switch language {
        case .french:
            hooks += ["Personne ne vous dit ça", "Arrêtez de faire cette erreur", "Regardez avant de commencer"]
        default:
            hooks += ["Nobody tells you this", "Stop making this mistake", "Watch this before you start"]
        }
        return hooks
    }

    /// Removes list numbers, bullets and quotes the model sometimes adds.
    private static func clean(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while let first = text.first, "0123456789.-–•*)\"“”'".contains(first) {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'"))
    }
}
