import Foundation
import NaturalLanguage

/// Coarse script-language check. Used only to decide whether the on-device recognizer's language
/// matches the script; the detected code is never shown as a language name (the detector often
/// labels Tagalog as Indonesian, for example).
public enum ScriptLanguage {
    public static func dominant(_ text: String) -> (code: String, confidence: Double)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        guard let lang = recognizer.dominantLanguage else { return nil }
        let confidence = recognizer.languageHypotheses(withMaximum: 1)[lang] ?? 0
        return (lang.rawValue, confidence)
    }

    /// True when the script looks like `code` (a base language such as "en") with at least `minConfidence`.
    public static func matches(_ text: String, recognizerLanguage code: String, minConfidence: Double = 0.5) -> Bool {
        guard let d = dominant(text) else { return true } // nothing to judge: keep word tracking
        let base = d.code.split(separator: "-").first.map(String.init) ?? d.code
        return base == code && d.confidence >= minConfidence
    }
}
