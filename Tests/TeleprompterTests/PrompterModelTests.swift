import Foundation
import PrompterCore
import Testing
@testable import Teleprompter

/// Speech stub: records start/stop, never touches the mic.
@MainActor
final class StubSpeech: SpeechSource {
    let events: AsyncStream<SpeechEvent>
    private let continuation: AsyncStream<SpeechEvent>.Continuation
    var starts = 0
    var stops = 0
    var lastTranscription: TranscriptionRequirement?
    var contextUpdates = 0

    init() {
        (events, continuation) = AsyncStream<SpeechEvent>.makeStream()
    }

    func start(contextualStrings: [String], transcription: TranscriptionRequirement) {
        starts += 1
        lastTranscription = transcription
    }
    func updateContext(contextualStrings: [String]) { contextUpdates += 1 }
    func stop() { stops += 1 }
}

@MainActor
@Suite(.serialized) struct PrompterModelTests {
    // Regression: clamping inside an @Observable didSet used to recurse forever and crash.
    @Test func settingsClampWithoutRecursion() {
        let model = PrompterModel(speech: StubSpeech())
        model.fontSize = 500
        #expect(model.fontSize == 72)
        model.fontSize = 1
        #expect(model.fontSize == 18)
        model.fontSize = 40
        #expect(model.fontSize == 40)
        model.panelWidth = 5000
        #expect(model.panelWidth == 900)
        model.linesVisible = 99
        #expect(model.linesVisible == 5)
        model.opacity = 0
        #expect(model.opacity == 0.2)
    }

    @Test func fontHotkeyStepsAndClamps() {
        let model = PrompterModel(speech: StubSpeech())
        model.fontSize = 70
        model.adjustFont(2)
        model.adjustFont(2)
        #expect(model.fontSize == 72)
    }

    // Regression: ⌃⌥V while voice mode was paused started the mic instead of switching to manual.
    @Test func voiceManualFromPausedVoiceGoesManualWithoutMic() {
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.mode = .voice
        #expect(!model.isListening)
        model.toggleMode()
        #expect(model.mode == .manual)
        #expect(speech.starts == 0)
        #expect(!model.isListening)
    }

    @Test func voiceManualWhileListeningStopsMic() {
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.startVoice()
        #expect(model.isListening)
        model.toggleMode()
        #expect(model.mode == .manual)
        #expect(!model.isListening)
        #expect(speech.stops >= 1)
    }

    @Test func voiceManualFromManualStartsListening() {
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.mode = .manual
        model.toggleMode()
        #expect(model.mode == .voice)
        #expect(speech.starts == 1)
        #expect(model.isListening)
    }

    // MARK: Follow strategy

    /// Short synthetic Tagalog text (not any real script).
    static let tagalog = """
    Magandang umaga sa inyong lahat. Ngayong araw ay pag-uusapan natin kung paano magluto ng masarap na adobo.
    Una, kailangan natin ng baboy, toyo, suka, bawang, at dahon ng laurel. Pagkatapos, ilagay ang lahat sa kaldero at hayaang kumulo.
    Maraming salamat po sa inyong pakikinig, at hanggang sa muli.
    """

    static let englishScript = sampleScript

    final class Clock { var t = 100.0 }

    func hybridModel(_ speech: StubSpeech = StubSpeech(), clock: Clock = Clock()) -> PrompterModel {
        let model = PrompterModel(speech: speech)
        model.clock = { clock.t }
        model.voiceStrategy = .hybrid
        model.setScript(Self.englishScript, persist: false)
        model.startVoice()
        model.handle(.listening)
        // Calibrate on silence (1 s).
        for _ in 0..<14 { clock.t += 0.08; model.handle(.level(0.02)) }
        return model
    }

    @Test func autoResolvesWordsForEnglishAndHybridForTagalog() {
        let model = PrompterModel(speech: StubSpeech())
        model.voiceStrategy = .auto
        model.setScript(Self.englishScript, persist: false)
        #expect(model.effectiveStrategy == .words)
        model.setScript(Self.tagalog, persist: false)
        #expect(model.effectiveStrategy == .hybrid)
        model.voiceStrategy = .words
        #expect(model.effectiveStrategy == .words)
    }

    @Test func hybridStartsWithOptionalTranscription() {
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.voiceStrategy = .hybrid
        model.startVoice()
        #expect(speech.lastTranscription == .optional)
        model.voiceStrategy = .words
        model.startVoice()
        #expect(speech.lastTranscription == .required)
    }

    @Test func hybridLevelsAdvanceCursorLine() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        #expect(model.cursorLine == 0)
        for _ in 0..<100 { clock.t += 0.08; model.handle(.level(0.8)) }
        #expect(model.cursorLine > 0)
    }

    @Test func hybridUsesRawLevelForPacing() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        // Display level high (decaying dot) but raw level silent: must not advance.
        for _ in 0..<30 { clock.t += 0.08; model.handle(.level(0.8, raw: 0.01)) }
        #expect(model.pacerPosition == 0)
        #expect(model.micLevel == 0.8)
        for _ in 0..<30 { clock.t += 0.08; model.handle(.level(0.1, raw: 0.8)) }
        #expect(model.pacerPosition > 0)
    }

    @Test func paceOnlySessionStaysHybridAfterLoadingEnglishScript() {
        let clock = Clock()
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.clock = { clock.t }
        model.voiceStrategy = .auto
        model.setScript(Self.tagalog, persist: false)
        model.startVoice()
        model.handle(.transcriptionUnavailable)
        model.handle(.listening)
        model.setScript(Self.englishScript, persist: false)
        #expect(model.effectiveStrategy == .hybrid)
        for _ in 0..<14 { clock.t += 0.08; model.handle(.level(0.02)) }
        for _ in 0..<100 { clock.t += 0.08; model.handle(.level(0.8)) }
        #expect(model.cursorLine > 0)
        model.stopVoice()
        #expect(model.effectiveStrategy == .words)
    }

    @Test func hybridSilenceHoldsPosition() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        for _ in 0..<50 { clock.t += 0.08; model.handle(.level(0.01)) }
        #expect(model.cursorLine == 0)
        #expect(model.pacerPosition == 0)
    }

    @Test func hybridConfidentTranscriptSnaps() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        for _ in 0..<50 { clock.t += 0.08; model.handle(.level(0.8)) } // pace ~ token 10
        let paced = model.pacerPosition
        model.handle(.transcript(TranscriptUpdate(
            text: "The highlighted line follows your voice and it waits whenever you stop talking", isFinal: true)))
        let last = model.doc.lines.firstIndex { $0.text.contains("talking") } ?? 99
        #expect(model.cursorLine == last)
        #expect(model.pacerPosition > paced)
    }

    @Test func hybridNonsenseTranscriptDoesNotMove() {
        let model = hybridModel()
        model.handle(.transcript(TranscriptUpdate(text: "banana purple telephone seventeen mountain", isFinal: true)))
        #expect(model.cursorLine == 0)
        #expect(model.pacerPosition == 0)
    }

    @Test func nudgeResetsPacerAndAligner() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        for _ in 0..<60 { clock.t += 0.08; model.handle(.level(0.8)) }
        model.nudge(-5)
        #expect(model.cursorLine == 0)
        #expect(model.pacerPosition == 0)
        model.nudge(2)
        #expect(model.cursorLine == 2)
        #expect(model.pacerPosition == Double(model.doc.firstToken(ofLine: 2)))
    }

    @Test func transcriptionUnavailableStillPaces() {
        let clock = Clock()
        let model = PrompterModel(speech: StubSpeech())
        model.clock = { clock.t }
        model.voiceStrategy = .hybrid
        model.setScript(Self.englishScript, persist: false)
        model.startVoice()
        model.handle(.transcriptionUnavailable)
        model.handle(.listening)
        #expect(model.statusMessage == PrompterModel.paceOnlyMessage)
        for _ in 0..<14 { clock.t += 0.08; model.handle(.level(0.02)) }
        for _ in 0..<100 { clock.t += 0.08; model.handle(.level(0.8)) }
        #expect(model.cursorLine > 0)
        #expect(model.isListening)
    }

    // MARK: Step 5

    @Test func switchingToHybridMidSessionStartsFromAlignerCursor() {
        let clock = Clock()
        let model = PrompterModel(speech: StubSpeech())
        model.clock = { clock.t }
        model.voiceStrategy = .words
        model.setScript(Self.englishScript, persist: false)
        model.startVoice()
        model.handle(.listening)
        model.handle(.transcript(TranscriptUpdate(
            text: "The highlighted line follows your voice and it waits whenever you stop talking", isFinal: true)))
        let line = model.cursorLine
        #expect(line > 0)
        model.voiceStrategy = .hybrid
        #expect(model.pacerPosition > 0)
        // Recalibrating: no advance during the first second, then no jump back.
        model.handle(.level(0.8))
        #expect(model.cursorLine == line)
        for _ in 0..<14 { clock.t += 0.08; model.handle(.level(0.02)) }
        for _ in 0..<10 { clock.t += 0.08; model.handle(.level(0.8)) }
        #expect(model.cursorLine >= line)
    }

    @Test func hybridSessionAfterWordTrackingDoesNotSnapBack() {
        let clock = Clock()
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.clock = { clock.t }
        model.voiceStrategy = .words
        model.setScript(Self.englishScript, persist: false)
        model.startVoice()
        model.handle(.listening)
        model.handle(.transcript(TranscriptUpdate(
            text: "The highlighted line follows your voice and it waits whenever you stop talking", isFinal: true)))
        let line = model.cursorLine
        #expect(line > 0)
        model.stopVoice()
        model.voiceStrategy = .hybrid
        model.startVoice()
        model.handle(.listening)
        for _ in 0..<14 { clock.t += 0.08; model.handle(.level(0.02)) }
        for _ in 0..<10 { clock.t += 0.08; model.handle(.level(0.8)) }
        #expect(model.cursorLine >= line)
    }

    @Test func hybridIgnoresSmallBackwardSnapButHonorsLargeReread() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        for _ in 0..<150 { clock.t += 0.08; model.handle(.level(0.8)) }
        let paced = Int(model.pacerPosition)
        #expect(paced > 20)
        let words = model.doc.tokens.map(\.norm)
        func say(_ r: Range<Int>) {
            model.handle(.transcript(TranscriptUpdate(text: words[r].joined(separator: " "), isFinal: true)))
        }
        // Small backward move (a late final lagging the pace by ~2 tokens): ignored.
        say((paced - 9)..<(paced - 1))
        #expect(Int(model.pacerPosition) == paced)
        // Large re-read (>= 4 tokens back): snaps back.
        say((paced - 16)..<(paced - 6))
        #expect(Int(model.pacerPosition) < paced - 4)
    }

    @Test func hybridNudgeAheadOfPaceLearnsRate() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        model.nudge(1) // establishes the first snap reference
        for _ in 0..<50 { clock.t += 0.08; model.handle(.level(0.8)) } // ~4 s speaking
        let before = model.paceRate
        model.nudge(6) // far ahead of the pace
        #expect(model.paceRate > before)
        #expect(model.paceRate <= VoicePacer.maxRate)
    }

    @Test func resetDoesNotChangeRate() {
        let clock = Clock()
        let model = hybridModel(clock: clock)
        model.nudge(1)
        for _ in 0..<50 { clock.t += 0.08; model.handle(.level(0.8)) }
        let before = model.paceRate
        model.reset()
        #expect(model.paceRate == before)
    }

    // MARK: Step 4

    @Test func stopVoiceClearsPreparingMessage() {
        let model = PrompterModel(speech: StubSpeech())
        model.startVoice()
        model.handle(.preparing(0.4))
        #expect(model.statusMessage != nil)
        model.stopVoice()
        #expect(model.statusMessage == nil)
    }

    @Test func stopVoiceKeepsFailureMessage() {
        let model = PrompterModel(speech: StubSpeech())
        model.startVoice()
        model.handle(.failure(.micDenied))
        model.stopVoice()
        #expect(model.statusMessage == SpeechFailure.micDenied.message)
    }

    @Test func scriptSettledRefreshesContextOnlyWhileListening() {
        let speech = StubSpeech()
        let model = PrompterModel(speech: speech)
        model.scriptSettled()
        #expect(speech.contextUpdates == 0)
        model.startVoice()
        model.scriptSettled()
        #expect(speech.contextUpdates == 1)
    }
}
