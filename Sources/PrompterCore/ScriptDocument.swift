import Foundation

public struct ScriptToken: Sendable, Equatable {
    /// Normalized form (lowercase, no punctuation, digits spelled out).
    public let norm: String
    /// Range of the original word in `ScriptDocument.plainText`. Shared by tokens expanded from one word.
    public let range: Range<String.Index>
    public let lineIndex: Int
    /// 0.3 for stopwords, else 1.0.
    public let weight: Double
}

public struct ScriptLine: Sendable, Equatable {
    public let index: Int
    public let text: String
    public let paragraph: Int
    public let startsParagraph: Bool
    /// Token indices belonging to this line.
    public let tokenRange: Range<Int>
}

public struct ScriptDocument: Sendable {
    public let plainText: String
    public let tokens: [ScriptToken]
    public let lines: [ScriptLine]

    public static let maxWordsPerLine = 9

    public init(text: String, isMarkdown: Bool = false, maxWordsPerLine: Int = ScriptDocument.maxWordsPerLine,
                stopwordWeight: Double = 0.3) {
        var plain = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if isMarkdown { plain = ScriptDocument.stripMarkdown(plain) }
        self.plainText = plain

        var tokens: [ScriptToken] = []
        var lines: [ScriptLine] = []
        var paragraph = 0
        var sawBlank = false
        var pendingParagraphStart = false

        for sourceLine in plain.split(separator: "\n", omittingEmptySubsequences: false) {
            let words = ScriptDocument.words(in: sourceLine)
            if words.isEmpty {
                if !lines.isEmpty { sawBlank = true }
                continue
            }
            if sawBlank { paragraph += 1; sawBlank = false; pendingParagraphStart = true }

            for chunk in ScriptDocument.chunks(of: words, in: plain, maxWords: max(1, maxWordsPerLine)) {
                let lineIndex = lines.count
                let start = tokens.count
                for w in chunk {
                    for norm in Normalizer.normalizeWord(String(plain[w])) {
                        tokens.append(ScriptToken(norm: norm, range: w, lineIndex: lineIndex,
                                                  weight: Normalizer.weight(for: norm, stopwordWeight: stopwordWeight)))
                    }
                }
                if tokens.count == start { continue } // punctuation only: not a line
                let text = String(plain[chunk.first!.lowerBound..<chunk.last!.upperBound])
                lines.append(ScriptLine(index: lineIndex, text: text, paragraph: paragraph,
                                        startsParagraph: pendingParagraphStart,
                                        tokenRange: start..<tokens.count))
                pendingParagraphStart = false
            }
        }
        self.tokens = tokens
        self.lines = lines
    }

    public var isEmpty: Bool { tokens.isEmpty }

    /// Index of the first token of a line (clamped).
    public func firstToken(ofLine line: Int) -> Int {
        guard !lines.isEmpty else { return 0 }
        return lines[min(max(line, 0), lines.count - 1)].tokenRange.lowerBound
    }

    /// Line shown for a cursor (-1 = nothing spoken yet -> line 0).
    public func lineIndex(forCursor cursor: Int) -> Int {
        guard !tokens.isEmpty else { return 0 }
        return tokens[min(max(cursor, 0), tokens.count - 1)].lineIndex
    }

    // MARK: Helpers

    private static func words(in line: Substring) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var i = line.startIndex
        while i < line.endIndex {
            while i < line.endIndex, line[i].isWhitespace { i = line.index(after: i) }
            guard i < line.endIndex else { break }
            let start = i
            while i < line.endIndex, !line[i].isWhitespace { i = line.index(after: i) }
            result.append(start..<i)
        }
        return result
    }

    /// Splits a source line's words into sentences, then into chunks of at most `maxWords` words.
    private static func chunks(of words: [Range<String.Index>], in text: String, maxWords: Int) -> [[Range<String.Index>]] {
        var sentences: [[Range<String.Index>]] = [[]]
        for w in words {
            sentences[sentences.count - 1].append(w)
            if endsSentence(text[w]) { sentences.append([]) }
        }
        var out: [[Range<String.Index>]] = []
        for s in sentences where !s.isEmpty {
            let parts = (s.count + maxWords - 1) / maxWords
            let size = (s.count + parts - 1) / parts
            var i = 0
            while i < s.count {
                out.append(Array(s[i..<min(i + size, s.count)]))
                i += size
            }
        }
        return out
    }

    private static func endsSentence(_ word: Substring) -> Bool {
        let trimmed = word.reversed().drop(while: { "\"'\u{201D}\u{2019})]*_".contains($0) })
        guard let last = trimmed.first else { return false }
        return ".!?\u{2026}".contains(last)
    }

    /// Removes common markdown syntax, keeping paragraph breaks.
    public static func stripMarkdown(_ input: String) -> String {
        var lines: [String] = []
        var inFence = false
        for raw in input.components(separatedBy: "\n") {
            var line = raw
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); continue }
            if inFence { lines.append(line); continue }
            if line.range(of: "^\\s*([-*_]\\s*){3,}$", options: .regularExpression) != nil { lines.append(""); continue }
            line = line.replacingOccurrences(of: "^\\s{0,3}#{1,6}\\s+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^\\s*>+\\s?", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "^\\s*([-*+]|\\d+[.)])\\s+", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            line = line.replacingOccurrences(of: "\\*+|~~|`", with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: "(?<![A-Za-z0-9])_+|_+(?![A-Za-z0-9])", with: "", options: .regularExpression)
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
