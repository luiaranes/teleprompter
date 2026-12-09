import Foundation

/// Tracks where the speaker is in the script from a stream of transcript updates.
/// Value type, no UI or audio dependencies.
public struct ScriptAligner: Sendable {
    public var config: AlignerConfig
    private let tokens: [ScriptToken]
    private let normTokens: [String]

    /// Index of last confirmed spoken script token; -1 = nothing spoken yet.
    public private(set) var cursor = -1
    /// Spoken tokens in all finalized results so far (only grows).
    public private(set) var finalizedCount = 0
    /// Total spoken-token count when the cursor last moved.
    public private(set) var countAtLastAccept = 0
    public private(set) var lastAcceptedAt: Date?
    /// Content-word matches behind the most recent cursor move made by `process`; 0 when it did not move.
    public private(set) var lastAcceptContentMatches = 0

    private var recentFinal: [String] = []
    private var volatile: [String] = []

    public init(tokens: [ScriptToken], config: AlignerConfig = AlignerConfig()) {
        self.tokens = tokens
        self.normTokens = tokens.map(\.norm)
        self.config = config
    }

    public var volatileTokenCount: Int { volatile.count }
    public var spokenTotal: Int { finalizedCount + volatile.count }
    /// Spoken tokens since the cursor last moved; never negative.
    public var newSpokenTokens: Int { max(0, spokenTotal - countAtLastAccept) }

    // MARK: Control

    /// Places the cursor so the first token of `line` is next. Used by Reset and manual nudges.
    public mutating func setCursor(toLineStart firstToken: Int) {
        cursor = min(max(firstToken - 1, -1), tokens.count - 1)
        countAtLastAccept = spokenTotal
        recentFinal.removeAll()
    }

    /// Moves the cursor to follow an external pace estimate. Unlike `setCursor` it keeps the recent
    /// transcript, so text just spoken can still match.
    public mutating func follow(to token: Int) {
        cursor = min(max(token, -1), tokens.count - 1)
        countAtLastAccept = spokenTotal
    }

    /// Call when audio resumes after a gap: forgets the unfinished hypothesis.
    public mutating func resumeAfterGap() {
        volatile = []
        countAtLastAccept = finalizedCount
    }

    // MARK: Input

    /// Feeds one transcript update. Returns true when the cursor moved.
    @discardableResult
    public mutating func process(text: String, isFinal: Bool, now: Date = Date()) -> Bool {
        lastAcceptContentMatches = 0
        let newTokens = Normalizer.tokens(from: text)
        if isFinal {
            finalizedCount += newTokens.count
            recentFinal.append(contentsOf: newTokens)
            if recentFinal.count > config.recentTokensKept {
                recentFinal.removeFirst(recentFinal.count - config.recentTokensKept)
            }
            volatile = []
        } else {
            volatile = newTokens
        }
        guard !tokens.isEmpty else { return false }

        var hypothesis = recentFinal + volatile
        if hypothesis.count > config.recentTokensKept {
            hypothesis.removeFirst(hypothesis.count - config.recentTokensKept)
        }
        let tail = Array(hypothesis.suffix(config.tailLength))
        let tailWeights = tail.map { Normalizer.weight(for: $0) }
        guard tailWeights.filter({ $0 >= 1.0 }).count >= config.minContentWordsInTail else { return false }

        let expected = cursor + newSpokenTokens
        let lo = max(0, cursor - config.windowBack)
        let hi = min(tokens.count - 1, cursor + config.windowForward)
        var moved = false
        if lo <= hi {
            let cands = scan(tail: tail, weights: tailWeights, lo: lo, hi: hi, expected: expected)
            if let target = pickLocal(cands, isFinal: isFinal, expected: expected) {
                accept(target.j, matches: target.contentMatches, now: now)
                moved = true
            }
        }
        if !moved, config.lostModeEnabled, newSpokenTokens >= config.lostAfterSpokenTokens {
            let cands = scan(tail: tail, weights: tailWeights, lo: 0, hi: tokens.count - 1, expected: nil)
            if let target = pickLost(cands, isFinal: isFinal) {
                accept(target.j, matches: target.contentMatches, now: now)
                moved = true
            }
        }
        return moved
    }

    private mutating func accept(_ j: Int, matches: Int, now: Date) {
        cursor = j
        lastAcceptContentMatches = matches
        countAtLastAccept = spokenTotal
        lastAcceptedAt = now
    }

    // MARK: Alignment

    private struct Candidate {
        let j: Int
        let score: Double
        let adjusted: Double
        let contentMatches: Int
    }

    /// Smith-Waterman of the tail against script[lo...hi]. A candidate end `j` must end on a matching token;
    /// unmatched trailing spoken tokens (ad-libs) are free.
    private func scan(tail: [String], weights: [Double], lo: Int, hi: Int, expected: Int?) -> [Candidate] {
        let m = tail.count, n = hi - lo + 1
        guard m > 0, n > 0 else { return [] }
        let stride = n + 1
        var H = [Double](repeating: 0, count: (m + 1) * stride)
        var C = [Int](repeating: 0, count: (m + 1) * stride)
        var bestScore = [Double](repeating: 0, count: n)
        var bestContent = [Int](repeating: 0, count: n)

        for i in 1...m {
            for c in 1...n {
                let tok = tokens[lo + c - 1]
                let s = TokenSimilarity.sim(tail[i - 1], tok.norm)
                let d = (i - 1) * stride + (c - 1)
                var best = 0.0, bestC = 0
                let diagScore = H[d] + (s > 0 ? tok.weight * s : -config.mismatchPenalty)
                let diagC = C[d] + ((s > 0 && tok.weight >= 1.0) ? 1 : 0)
                if diagScore > best { best = diagScore; bestC = diagC }
                let up = H[(i - 1) * stride + c] - config.gapPenalty
                if up > best { best = up; bestC = C[(i - 1) * stride + c] }
                let left = H[i * stride + c - 1] - config.gapPenalty
                if left > best { best = left; bestC = C[i * stride + c - 1] }
                H[i * stride + c] = best
                C[i * stride + c] = bestC
                if s > 0, best > bestScore[c - 1] {
                    bestScore[c - 1] = best
                    bestContent[c - 1] = bestC
                }
            }
        }
        var out: [Candidate] = []
        for c in 0..<n where bestScore[c] > 0 {
            let j = lo + c
            var adj = bestScore[c]
            if let expected {
                adj -= config.distancePenaltyPerToken * Double(max(0, abs(j - expected) - config.distanceFreeZone))
            }
            out.append(Candidate(j: j, score: bestScore[c], adjusted: adj, contentMatches: bestContent[c]))
        }
        return out
    }

    /// Best candidate with ambiguity guard: if a similarly scored runner-up sits elsewhere, prefer the one nearest `expected`.
    private func choose(_ cands: [Candidate], expected: Int) -> Candidate? {
        guard let best = cands.max(by: { a, b in
            a.adjusted != b.adjusted ? a.adjusted < b.adjusted : abs(a.j - expected) > abs(b.j - expected)
        }) else { return nil }
        let near = cands.filter { $0.adjusted >= best.adjusted - config.ambiguityMargin }
        if near.contains(where: { abs($0.j - best.j) > config.ambiguityDistance }) {
            return near.min(by: { a, b in
                let da = abs(a.j - expected), db = abs(b.j - expected)
                return da != db ? da < db : a.adjusted > b.adjusted
            })
        }
        return best
    }

    private func pickLocal(_ cands: [Candidate], isFinal: Bool, expected: Int) -> Candidate? {
        let forwardMin = isFinal ? config.forwardFinalMin : config.forwardVolatileMin
        // Volatile results are forward-only: backward candidates are not even considered.
        let pool = isFinal ? cands : cands.filter { $0.j >= cursor }
        guard let best = choose(pool, expected: expected) else { return nil }
        if best.j > cursor {
            return best.adjusted >= forwardMin ? best : nil
        }
        if best.j < cursor {
            if isFinal, best.adjusted >= config.backwardMin, best.contentMatches >= config.backwardMinContentMatches {
                return best
            }
            // Backward rejected: fall back to the best forward candidate.
            let fwd = cands.filter { $0.j > cursor }
            if let f = choose(fwd, expected: expected), f.adjusted >= forwardMin { return f }
        }
        return nil
    }

    private func pickLost(_ cands: [Candidate], isFinal: Bool) -> Candidate? {
        let pool = isFinal ? cands : cands.filter { $0.j > cursor }
        guard let best = pool.max(by: { $0.adjusted < $1.adjusted }),
              best.j != cursor,
              best.contentMatches >= config.lostMinContentMatches,
              best.adjusted >= config.forwardFinalMin else { return nil }
        let runnerUp = cands.filter { abs($0.j - best.j) > config.ambiguityDistance }.map(\.adjusted).max() ?? 0
        return best.adjusted - runnerUp >= config.lostLead ? best : nil
    }
}
