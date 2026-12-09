import Foundation

/// All tunable constants for script alignment.
public struct AlignerConfig: Sendable, Equatable {
    // Hypothesis
    public var recentTokensKept = 50
    public var tailLength = 8
    public var minContentWordsInTail = 2

    // Search window around the cursor
    public var windowBack = 20
    public var windowForward = 60

    // Smith-Waterman scoring
    public var mismatchPenalty = 0.5
    public var gapPenalty = 0.6

    // Distance adjustment: subtract perTokenPenalty * max(0, |j - expected| - freeZone)
    public var distancePenaltyPerToken = 0.05
    public var distanceFreeZone = 6

    // Ambiguity guard
    public var ambiguityMargin = 0.75
    public var ambiguityDistance = 8

    // Acceptance thresholds (applied to the distance-adjusted score)
    public var forwardFinalMin = 2.5
    public var forwardVolatileMin = 3.0
    public var backwardMin = 4.0
    public var backwardMinContentMatches = 4

    // Lost mode (whole-script search)
    public var lostAfterSpokenTokens = 12
    public var lostMinContentMatches = 5
    public var lostLead = 1.0
    /// Hybrid follow mode turns whole-script jumps off: the pace already tracks position.
    public var lostModeEnabled = true

    // Hybrid follow: a recognizer move snaps the pace only with at least this many content-word matches.
    public var hybridSnapMinContentMatches = 3

    public init() {}
}
