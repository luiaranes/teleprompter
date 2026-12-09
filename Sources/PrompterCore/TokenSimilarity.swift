import Foundation

public enum TokenSimilarity {
    public static let minimumRatio = 0.75

    /// 1.0 if equal, else Levenshtein ratio when >= 0.75, else 0.
    public static func sim(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let ratio = levenshteinRatio(a, b)
        return ratio >= minimumRatio ? ratio : 0
    }

    /// 1 - distance / max(length).
    public static func levenshteinRatio(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        let longest = max(x.count, y.count)
        if longest == 0 { return 1 }
        if x.isEmpty || y.isEmpty { return 0 }
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &cur)
        }
        return 1.0 - Double(prev[y.count]) / Double(longest)
    }
}
