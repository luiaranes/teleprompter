import Testing
@testable import PrompterCore

@Suite struct VoicePacerTests {
    /// Calibrates on `ambient` for 1.1 s; returns the pacer and the current time.
    func calibrated(ambient: Float = 0.0, tokens: Int = 500) -> (VoicePacer, Double) {
        var p = VoicePacer(tokenCount: tokens)
        var t = 10.0
        p.begin(now: t)
        for _ in 0..<14 { t += 0.08; p.update(level: ambient, now: t) }
        return (p, t)
    }

    func run(_ p: inout VoicePacer, _ t: inout Double, level: Float, seconds: Double) {
        var elapsed = 0.0
        while elapsed < seconds { t += 0.08; elapsed += 0.08; p.update(level: level, now: t) }
    }

    // Regression: pacing must stop shortly after the (raw) level drops, not ~0.8 s later.
    @Test func stopsWithinPointThreeSecondsOfSilence() {
        var (p, t) = calibrated()
        run(&p, &t, level: 0.7, seconds: 2)
        let stopAt = p.position
        run(&p, &t, level: 0.01, seconds: 2)
        // 0.25 s hangover + one 0.08 s tick at 2.5 words/s ≈ 0.83 words.
        #expect(p.position - stopAt <= 0.3 * 2.5 + 0.2 * 1)
    }

    @Test func sensitivityChangeAppliesWithoutRecalibrating() {
        var (p, t) = calibrated(ambient: 0.3)
        #expect(abs(p.threshold - 0.45) < 0.001)
        run(&p, &t, level: 0.5, seconds: 1)
        let moved = p.position
        #expect(moved > 0)
        p.setSensitivityMargin(0.3)
        #expect(abs(p.threshold - 0.6) < 0.001)
        run(&p, &t, level: 0.5, seconds: 1)
        // At most the hangover tail after the threshold rose above the level.
        #expect(p.position - moved <= 0.35 * 2.5)
    }

    @Test func speakingAdvancesAtPace() {
        var (p, t) = calibrated()
        run(&p, &t, level: 0.7, seconds: 4)
        #expect(abs(p.position - 10) <= 1.2)
    }

    @Test func silenceDoesNotMove() {
        var (p, t) = calibrated()
        run(&p, &t, level: 0.01, seconds: 5)
        #expect(p.position == 0)
    }

    @Test func noAdvanceDuringCalibration() {
        var p = VoicePacer(tokenCount: 100)
        var t = 5.0
        p.begin(now: t)
        for _ in 0..<8 { t += 0.08; p.update(level: 0.9, now: t) }
        #expect(p.position == 0)
    }

    @Test func shortDipInsideHangoverKeepsAdvancing() {
        var (p, t) = calibrated()
        run(&p, &t, level: 0.7, seconds: 1)
        let before = p.position
        run(&p, &t, level: 0.01, seconds: 0.24)
        #expect(p.position > before + 0.4)
    }

    @Test func ambientNoiseRaisesThreshold() {
        var (p, t) = calibrated(ambient: 0.4)
        run(&p, &t, level: 0.45, seconds: 2)
        #expect(p.position == 0)
        run(&p, &t, level: 0.7, seconds: 2)
        #expect(p.position > 3)
    }

    @Test func setResetsPosition() {
        var (p, t) = calibrated()
        run(&p, &t, level: 0.7, seconds: 3)
        p.set(position: 2)
        #expect(p.position == 2)
    }

    @Test func snapAdaptsRateWithinClamps() {
        var (p, t) = calibrated()
        p.snap(to: 10, now: t)
        run(&p, &t, level: 0.7, seconds: 4)
        p.snap(to: 30, now: t) // observed ~5 wps
        #expect(p.wordsPerSecond > 2.5 && p.wordsPerSecond <= 5)
        let r = p.wordsPerSecond
        run(&p, &t, level: 0.7, seconds: 4)
        p.snap(to: 400, now: t) // absurd rate clamps
        #expect(p.wordsPerSecond <= 5 && p.wordsPerSecond > r)
        run(&p, &t, level: 0.7, seconds: 4)
        p.snap(to: 401, now: t) // very slow: clamps at floor side
        #expect(p.wordsPerSecond >= 1)
    }

    @Test func snapWithoutEnoughSpeechKeepsRate() {
        var (p, t) = calibrated()
        p.snap(to: 10, now: t)
        run(&p, &t, level: 0.7, seconds: 1)
        p.snap(to: 100, now: t)
        #expect(p.wordsPerSecond == 2.5)
    }

    @Test func clampsAtScriptEnd() {
        var (p, t) = calibrated(tokens: 8)
        run(&p, &t, level: 0.7, seconds: 10)
        #expect(p.position == 7)
    }
}

@Suite struct VoicePacerCalibrationTests {
    @Test func calibrationRobustToImmediateSpeech() {
        var p = VoicePacer(tokenCount: 500)
        var t = 10.0
        p.begin(now: t)
        var elapsed = 0.0
        while !(p.ambientLevel != nil) {
            t += 0.08; elapsed += 0.08
            p.update(level: elapsed <= 0.3 ? 0.1 : 0.6, now: t)
        }
        #expect((p.ambientLevel ?? 1) <= 0.15)
    }
}
