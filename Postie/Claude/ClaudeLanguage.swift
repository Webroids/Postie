import Foundation
import NaturalLanguage

/// Which language Claude writes in. Detected on the Mac and stated in every prompt, so the answer never drifts
/// into English (or the system prompt's language) when the mail is German, French or anything else.
nonisolated enum ClaudeLanguage {
    /// Below this the recognizer is guessing; short texts like "ok?" fall back to the Mac's language.
    static let minimumConfidence = 0.6

    /// The dominant language of `texts`, tried in order, or nil when none is clear.
    static func detect(_ texts: [String]) -> NLLanguage? {
        for text in texts {
            let sample = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
            guard sample.count >= 12 else { continue }
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(sample)
            if let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= minimumConfidence {
                return language
            }
        }
        return nil
    }

    /// The Mac's own language, for when the text gives no clear answer.
    static func preferred(_ preferredLanguages: [String] = Locale.preferredLanguages) -> NLLanguage {
        NLLanguage(Locale(identifier: preferredLanguages.first ?? "en").language.languageCode?.identifier ?? "en")
    }

    /// The line added to a prompt, for example "Write in German." Swiss Macs get Swiss spelling for German.
    static func instruction(for texts: [String], region: String? = Locale.current.region?.identifier,
                            preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let language = detect(texts) ?? preferred(preferredLanguages)
        let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) ?? language.rawValue
        if language == .german, region == "CH" {
            return "Write in Swiss Standard German (Swiss spelling: ss, never ß)."
        }
        return "Write in \(name)."
    }
}
