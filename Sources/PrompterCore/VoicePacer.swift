import Foundation

/// Language-agnostic pace follower: advances a token position while the mic level says the user is
/// speaking. Value type, no audio dependencies; levels are the 0...1 values from the mic meter.
public struct VoicePacer: Sendable {
    public static let minRate = 1.0
    public static let maxRate = 5.0

    public private(set) var position: Double = 0
    public private(set) var wordsPerSecond: Double = 2.5
    public private(set) var sensitivityMargin: Double
    public let minThreshold = 0.2
    public let calibrationDuration: TimeInterval = 1.0
    /// Bridges gaps between words. Kept short because pacing uses the raw (unsmoothed) mic level.
    public let hangover: TimeInterval = 0.25
    public private(set) var threshold: Double = 0.2
    public private(set) var isCalibrating = false

    private var tokenCount: Int
    private var calibrationStart: TimeInterval = 0
    private var calibrationSamples: [Float] = []
    /// Low-percentile (~17th) ambient level, robust to speech starting during calibration from the last calibration; nil until calibrated.
    public private(set) var ambientLevel: Double?
    private var lastUpdate: TimeInterval?
    private var speakingUntil: TimeInterval = -1
    private var speakingTime: TimeInterval = 0
    private var lastSnap: (token: Int, speakingTime: TimeInterval)?

    public init(tokenCount: Int, sensitivityMargin: Double = 0.15) {
        self.tokenCount = tokenCount
        self.sensitivityMargin = sensitivityMargin
    }

    public mutating func setTokenCount(_ n: Int) {
        tokenCount = n
        position = clamp(position)
    }

    /// Starts (or restarts) noise calibration. No advancing for the first second.
    public mutating func begin(now: TimeInterval) {
        isCalibrating = true
        calibrationStart = now
        calibrationSamples.removeAll()
        lastUpdate = nil
        speakingUntil = -1
    }

    /// Returns true when the integer token position changed.
    @discardableResult
    public mutating func update(level: Float, now: TimeInterval) -> Bool {
        if isCalibrating {
            calibrationSamples.append(level)
            if now - calibrationStart >= calibrationDuration {
                let sorted = calibrationSamples.sorted()
                ambientLevel = Double(sorted[sorted.count / 6])
                recomputeThreshold()
                isCalibrating = false
                lastUpdate = now
            }
            return false
        }
        let dt = min(max(now - (lastUpdate ?? now), 0), 0.25)
        lastUpdate = now
        if Double(level) > threshold { speakingUntil = now + hangover }
        guard now < speakingUntil, tokenCount > 0 else { return false }
        let before = Int(position)
        position = clamp(position + wordsPerSecond * dt)
        speakingTime += dt
        return Int(position) != before
    }

    /// Changes the sensitivity; applies immediately when already calibrated.
    public mutating func setSensitivityMargin(_ margin: Double) {
        sensitivityMargin = margin
        recomputeThreshold()
    }

    private mutating func recomputeThreshold() {
        guard let ambientLevel else { return }
        threshold = max(minThreshold, ambientLevel + sensitivityMargin)
    }

    public mutating func set(position p: Double) {
        position = clamp(p)
        lastSnap = nil
    }

    /// Jump to a position the recognizer confirmed; adapts the pace to the observed reading speed.
    public mutating func snap(to token: Int, now: TimeInterval) {
        if let prev = lastSnap {
            let spoke = speakingTime - prev.speakingTime
            let advanced = token - prev.token
            if spoke >= 3, advanced > 0 {
                let observed = Double(advanced) / spoke
                wordsPerSecond = min(max(0.7 * wordsPerSecond + 0.3 * observed, Self.minRate), Self.maxRate)
            }
            if spoke >= 3 || advanced <= 0 { lastSnap = (token, speakingTime) }
        } else {
            lastSnap = (token, speakingTime)
        }
        position = clamp(Double(token))
    }

    private func clamp(_ p: Double) -> Double {
        min(max(p, 0), Double(max(tokenCount - 1, 0)))
    }
}
