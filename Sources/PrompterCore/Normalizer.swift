import Foundation

/// Turns raw text (script words or speech hypotheses) into comparable tokens.
public enum Normalizer {
    public static let stopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "if", "so", "of", "to", "in", "on", "at", "by", "for",
        "with", "from", "as", "is", "are", "was", "were", "be", "been", "am", "it", "its", "this",
        "that", "these", "those", "i", "you", "he", "she", "we", "they", "me", "him", "her", "us",
        "them", "my", "your", "his", "our", "their", "do", "does", "did", "have", "has", "had",
        "not", "no", "um", "uh", "oh", "up", "out", "can", "will", "just", "than", "then", "there",
        "here", "what", "which", "who", "about", "into", "over",
    ]

    public static func isStopword(_ norm: String) -> Bool { stopwords.contains(norm) }

    public static func weight(for norm: String, stopwordWeight: Double = 0.3) -> Double {
        isStopword(norm) ? stopwordWeight : 1.0
    }

    /// Normalizes a full piece of text (whitespace separated) into tokens.
    public static func tokens(from text: String) -> [String] {
        var out: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) {
            out.append(contentsOf: normalizeWord(String(word)))
        }
        return out
    }

    /// Normalizes a single whitespace-delimited word into zero or more tokens.
    /// Lowercases, folds diacritics, removes apostrophes, splits on other punctuation,
    /// and expands digit runs into spelled-out words.
    public static func normalizeWord(_ raw: String) -> [String] {
        var s = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        // Remove apostrophes outright ("don't" -> "dont").
        for ch in ["'", "\u{2019}", "\u{2018}", "\u{02BC}", "`"] { s = s.replacingOccurrences(of: ch, with: "") }
        // "1,000" -> "1000"; "3.5" -> "3 point 5"
        s = s.replacingOccurrences(of: "(?<=\\d),(?=\\d{3})", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<=\\d)\\.(?=\\d)", with: " point ", options: .regularExpression)

        var out: [String] = []
        var run = ""
        var runIsDigits = false
        var lastWasNumber = false

        func flush() {
            guard !run.isEmpty else { return }
            if runIsDigits {
                out.append(contentsOf: spell(digits: run))
            } else if !ordinalSuffixes.contains(run) || out.isEmpty || !lastWasNumber {
                out.append(run)
            }
            lastWasNumber = runIsDigits
            run = ""
        }
        for ch in s {
            if ch.isNumber, ch.isASCII {
                if !runIsDigits { flush() }
                runIsDigits = true
                run.append(ch)
            } else if ch.isLetter {
                if runIsDigits { flush() }
                runIsDigits = false
                run.append(ch)
            } else {
                flush()
                runIsDigits = false
                lastWasNumber = false
                run = ""
            }
        }
        flush()
        // "point" already expanded as letters; everything else is final.
        return out.filter { !$0.isEmpty }
    }

    private static let ordinalSuffixes: Set<String> = ["st", "nd", "rd", "th"]

    private static func spell(digits: String) -> [String] {
        let perDigit = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        if digits.count > 15 || (digits.count > 1 && digits.hasPrefix("0")) {
            return digits.compactMap { $0.wholeNumberValue }.map { perDigit[$0] }
        }
        guard let n = Int(digits) else { return [] }
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .spellOut
        let spelled = f.string(from: NSNumber(value: n)) ?? digits
        return spelled
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter })
            .map(String.init)
    }
}
