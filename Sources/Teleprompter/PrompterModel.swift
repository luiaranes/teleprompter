import AppKit
import Foundation
import Observation
import PrompterCore

enum PrompterMode: String { case manual, voice }

enum VoiceStrategy: String, CaseIterable {
    case auto, words, hybrid

    var title: String {
        switch self {
        case .auto: "Auto"
        case .words: "Word tracking"
        case .hybrid: "Pace + snap"
        }
    }
}

enum VoiceState: Equatable {
    case idle
    case preparing(Double?)
    case listening
}

let sampleScript = """
Welcome to your teleprompter.
This panel sits just under the camera notch and stays on top of other windows.

Press Control Option P to start listening, and just read naturally.
The highlighted line follows your voice, and it waits whenever you stop talking.

If you skip a sentence, the script catches up within a few words.
If you ad-lib, it holds its place until you return to the script.
Press Control Option V to switch to manual mode, then use the arrow keys to move line by line.

Choose Edit Script from the menu bar icon to paste your own words.
Good luck with the recording!
"""

@MainActor @Observable
final class PrompterModel {
    // MARK: Script
    private(set) var scriptText: String
    private(set) var doc: ScriptDocument
    private var aligner: ScriptAligner
    private var pacer: VoicePacer
    private(set) var cursorLine = 0
    /// Bumped when the script or line layout changes, so the view re-anchors without animation.
    private(set) var layoutRevision = 0

    // MARK: State
    var mode: PrompterMode = .voice
    private(set) var voiceState: VoiceState = .idle
    private(set) var statusMessage: String?
    private(set) var lastFailure: SpeechFailure?
    private(set) var micLevel: Float = 0
    private(set) var lastTranscript = ""
    private(set) var transcriptCount = 0
    /// True when the script's language differs from the on-device recognizer's (English).
    private(set) var scriptLanguageDiffers = false
    var panelVisible = true
    var hotkeyUnavailable: Set<HotkeyAction> = []

    var isListening: Bool { voiceState != .idle }

    // MARK: Settings (persisted)
    // Under @Observable, assigning a property inside its own didSet re-enters didSet (infinite recursion),
    // so clamp only when out of range; the re-entrant call then sees an in-range value and does the work once.
    var fontSize: Double {
        didSet {
            let c = min(max(fontSize, 18), 72)
            if c != fontSize { fontSize = c; return }
            save("fontSize", fontSize); relayout()
        }
    }
    var panelWidth: Double {
        didSet {
            let c = min(max(panelWidth, 280), 900)
            if c != panelWidth { panelWidth = c; return }
            save("panelWidth", panelWidth); relayout()
        }
    }
    var linesVisible: Int {
        didSet {
            let c = min(max(linesVisible, 3), 5)
            if c != linesVisible { linesVisible = c; return }
            save("linesVisible", linesVisible)
        }
    }
    var opacity: Double {
        didSet {
            let c = min(max(opacity, 0.2), 1)
            if c != opacity { opacity = c; return }
            save("opacity", opacity)
        }
    }
    var mirror: Bool { didSet { save("mirror", mirror) } }
    var clickThrough: Bool { didSet { save("clickThrough", clickThrough) } }
    var panelOffset: CGSize { didSet { save("panelOffsetX", Double(panelOffset.width)); save("panelOffsetY", Double(panelOffset.height)) } }

    var voiceStrategy: VoiceStrategy {
        didSet { save("voiceStrategy", voiceStrategy.rawValue); syncPacerToHybrid() }
    }
    /// True once the pacer has been aligned for the current hybrid listening session.
    @ObservationIgnored private var pacerActive = false

    /// When hybrid becomes the effective strategy mid-session, start the pacer from the aligner's
    /// cursor (it may be stale) and recalibrate; otherwise just track the flag.
    private func syncPacerToHybrid() {
        let now = isListening && voiceState == .listening && effectiveStrategy == .hybrid
        if now && !pacerActive {
            pacer.set(position: Double(max(aligner.cursor, 0)))
            pacer.begin(now: clock())
        }
        pacerActive = now
    }
    /// Margin above the ambient noise level that counts as speaking (hybrid mode).
    var voiceSensitivity: Double {
        didSet {
            let c = min(max(voiceSensitivity, 0.05), 0.4)
            if c != voiceSensitivity { voiceSensitivity = c; return }
            save("voiceSensitivity", voiceSensitivity)
            pacer.setSensitivityMargin(voiceSensitivity)
        }
    }

    /// Strategy actually in use: `.auto` resolves from the script language.
    var effectiveStrategy: VoiceStrategy {
        // With no speech model running, word tracking can't work: keep following the pace.
        if transcriptionUnavailable, isListening { return .hybrid }
        return switch voiceStrategy {
        case .auto: scriptLanguageDiffers ? .hybrid : .words
        case .words, .hybrid: voiceStrategy
        }
    }

    static let recognizerLanguage = "en"

    @ObservationIgnored let debugVoice = UserDefaults.standard.bool(forKey: "debugVoice")
    @ObservationIgnored var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    @ObservationIgnored private var voiceStartedAt: TimeInterval = 0
    @ObservationIgnored private var debugLog: FileHandle?
    private(set) var transcriptionUnavailable = false
    @ObservationIgnored private var languageNoteShown = false
    @ObservationIgnored private let speech: SpeechSource
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private let defaults = UserDefaults.standard

    init(speech: SpeechSource) {
        self.speech = speech
        let d = UserDefaults.standard
        func num(_ k: String, _ def: Double) -> Double { d.object(forKey: k) == nil ? def : d.double(forKey: k) }
        fontSize = num("fontSize", 34)
        panelWidth = num("panelWidth", 460)
        linesVisible = Int(num("linesVisible", 4))
        opacity = num("opacity", 0.85)
        mirror = d.bool(forKey: "mirror")
        clickThrough = d.bool(forKey: "clickThrough")
        panelOffset = CGSize(width: num("panelOffsetX", 0), height: num("panelOffsetY", 0))
        voiceStrategy = d.string(forKey: "voiceStrategy").flatMap(VoiceStrategy.init(rawValue:)) ?? .auto
        voiceSensitivity = min(max(num("voiceSensitivity", 0.15), 0.05), 0.4)

        let text = Self.loadSavedScript() ?? sampleScript
        scriptText = text
        let wpl = Self.wordsPerLine(width: num("panelWidth", 460), fontSize: num("fontSize", 34))
        let document = ScriptDocument(text: text, maxWordsPerLine: wpl)
        doc = document
        aligner = ScriptAligner(tokens: document.tokens)
        pacer = VoicePacer(tokenCount: document.tokens.count, sensitivityMargin: min(max(num("voiceSensitivity", 0.15), 0.05), 0.4))
        wordsPerLineInUse = wpl
        scriptLanguageDiffers = !ScriptLanguage.matches(text, recognizerLanguage: Self.recognizerLanguage)
    }

    func start() {
        guard eventTask == nil else { return }
        let stream = speech.events
        eventTask = Task { [weak self] in
            for await event in stream { self?.handle(event) }
        }
    }

    // MARK: Geometry

    var lineHeight: Double { fontSize * 1.3 + 8 }
    static let footerHeight: Double = 26
    var panelSize: CGSize {
        CGSize(width: panelWidth, height: Double(linesVisible) * lineHeight + Self.footerHeight + 16)
    }

    static func wordsPerLine(width: Double, fontSize: Double) -> Int {
        let chars = (width - 56) / (fontSize * 0.46)
        return min(max(Int(chars / 5.5), 3), 12)
    }

    private func relayout() {
        let wpl = Self.wordsPerLine(width: panelWidth, fontSize: fontSize)
        if wpl != wordsPerLineInUse {
            wordsPerLineInUse = wpl
            doc = ScriptDocument(text: scriptText, maxWordsPerLine: wpl)
            cursorLine = doc.lineIndex(forCursor: aligner.cursor)
        }
        layoutRevision += 1
    }
    @ObservationIgnored private var wordsPerLineInUse = -1

    // MARK: Script

    func setScript(_ text: String, persist: Bool = true) {
        guard text != scriptText else { return }
        scriptText = text
        wordsPerLineInUse = Self.wordsPerLine(width: panelWidth, fontSize: fontSize)
        doc = ScriptDocument(text: text, maxWordsPerLine: wordsPerLineInUse)
        aligner = ScriptAligner(tokens: doc.tokens)
        pacer.setTokenCount(doc.tokens.count)
        pacer.set(position: 0)
        scriptLanguageDiffers = !ScriptLanguage.matches(text, recognizerLanguage: Self.recognizerLanguage)
        syncPacerToHybrid()
        cursorLine = 0
        layoutRevision += 1
        if persist { Self.saveScript(text) }
    }

    func loadFile(_ url: URL) {
        guard let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            statusMessage = "Could not read \(url.lastPathComponent)"
            return
        }
        let ext = url.pathExtension.lowercased()
        let isMarkdown = ext == "md" || ext == "markdown"
        setScript(isMarkdown ? ScriptDocument.stripMarkdown(raw) : raw)
        statusMessage = nil
        goToLine(0)
        scriptSettled()
    }

    // MARK: Cursor

    func goToLine(_ line: Int, learnRate: Bool = false) {
        guard !doc.lines.isEmpty else { cursorLine = 0; return }
        let target = min(max(line, 0), doc.lines.count - 1)
        let first = doc.firstToken(ofLine: target)
        aligner.setCursor(toLineStart: first)
        if learnRate { pacer.snap(to: first, now: clock()) } else { pacer.set(position: Double(first)) }
        cursorLine = target
    }

    /// In hybrid while listening, a nudge is a confirmed position, so it also teaches the pace.
    func nudge(_ delta: Int) {
        let learn = isListening && voiceState == .listening && effectiveStrategy == .hybrid
        goToLine(cursorLine + delta, learnRate: learn)
    }
    func reset() { goToLine(0) }

    // MARK: Voice control

    func startVoice() {
        mode = .voice
        statusMessage = nil
        lastFailure = nil
        voiceState = .preparing(nil)
        transcriptionUnavailable = false
        languageNoteShown = false
        pacerActive = false
        aligner.resumeAfterGap()
        voiceStartedAt = clock()
        openDebugLog()
        let hybrid = effectiveStrategy == .hybrid
        speech.start(contextualStrings: contextualStrings(), transcription: hybrid ? .optional : .required)
    }

    func stopVoice() {
        speech.stop()
        pacerActive = false
        voiceState = .idle
        micLevel = 0
        closeDebugLog()
        if lastFailure == nil { statusMessage = nil }
    }

    /// Call when the script has been replaced wholesale (file load, editor window closed).
    func scriptSettled() {
        if isListening { speech.updateContext(contextualStrings: contextualStrings()) }
    }

    /// Start/pause hotkey.
    func togglePlay() {
        if isListening { stopVoice() } else { startVoice() }
    }

    /// Voice/manual hotkey. Also the retry path after a failure.
    /// Voice -> manual (stopping the mic if on) whether or not listening; manual -> voice starts listening.
    /// After a failure the model is already in manual, so this is also the retry path.
    func toggleMode() {
        if mode == .voice {
            if isListening { stopVoice() }
            mode = .manual
            statusMessage = nil
        } else {
            startVoice()
        }
    }

    func retryVoice() { startVoice() }

    func toggleClickThrough() { clickThrough.toggle() }
    func togglePanel() { panelVisible.toggle() }
    func adjustFont(_ delta: Double) { fontSize += delta }

    private func contextualStrings() -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in doc.tokens where t.weight >= 1.0 && t.norm.count >= 5 {
            if seen.insert(t.norm).inserted { out.append(t.norm) }
            if out.count >= 200 { break }
        }
        return out
    }

    // MARK: Events

    func handle(_ event: SpeechEvent) {
        switch event {
        case .transcript(let u):
            transcriptCount += 1
            lastTranscript = u.text
            if debugVoice { writeDebug(u) }
            guard mode == .voice, isListening else { return }
            if effectiveStrategy == .hybrid {
                aligner.config.lostModeEnabled = false
                let before = aligner.cursor
                if aligner.process(text: u.text, isFinal: u.isFinal) {
                    let paced = Int(pacer.position)
                    if aligner.lastAcceptContentMatches >= aligner.config.hybridSnapMinContentMatches {
                        if aligner.cursor < paced, paced - aligner.cursor < 4 {
                            aligner.follow(to: paced) // late final lagging the pace: ignore small backward moves
                        } else {
                            pacer.snap(to: aligner.cursor, now: clock())
                        }
                    } else {
                        aligner.follow(to: before) // too weak to trust: keep the pace position
                    }
                    cursorLine = doc.lineIndex(forCursor: aligner.cursor)
                }
            } else {
                aligner.config.lostModeEnabled = true
                if aligner.process(text: u.text, isFinal: u.isFinal) {
                    cursorLine = doc.lineIndex(forCursor: aligner.cursor)
                }
            }
        case .level(let l, let raw):
            micLevel = isListening ? l : 0
            if isListening, mode == .voice, voiceState == .listening, effectiveStrategy == .hybrid,
               pacer.update(level: raw ?? l, now: clock()) {
                aligner.follow(to: Int(pacer.position))
                cursorLine = doc.lineIndex(forCursor: Int(pacer.position))
            }
        case .preparing(let p):
            guard isListening else { return }
            voiceState = .preparing(p)
            statusMessage = p.map { "Downloading speech model \u{2014} \(Int($0 * 100))%" } ?? "Preparing speech model\u{2026}"
        case .listening:
            guard isListening else { return }
            voiceState = .listening
            aligner.resumeAfterGap()
            let wasActive = pacerActive
            pacer.begin(now: clock()) // calibrate ambient noise once audio is really flowing
            pacerActive = effectiveStrategy == .hybrid
            // A word-tracking session leaves the pacer at its old position; re-anchor to the aligner
            // so the first pacer update doesn't yank the cursor back. Skipped when already in sync
            // (keeps the learned-rate reference) and for mid-session audio restarts (wasActive).
            if effectiveStrategy == .hybrid, !wasActive, Int(pacer.position) != max(aligner.cursor, 0) {
                pacer.set(position: Double(max(aligner.cursor, 0)))
            }
            statusMessage = transcriptionUnavailable ? Self.paceOnlyMessage : nil
            if !transcriptionUnavailable, scriptLanguageDiffers, effectiveStrategy == .hybrid, !languageNoteShown {
                languageNoteShown = true
                statusMessage = Self.languageNote
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(6))
                    if self?.statusMessage == Self.languageNote { self?.statusMessage = nil }
                }
            }
        case .transcriptionUnavailable:
            guard isListening else { return }
            transcriptionUnavailable = true
            statusMessage = Self.paceOnlyMessage
            syncPacerToHybrid()
        case .failure(let f):
            voiceState = .idle
            micLevel = 0
            closeDebugLog()
            mode = .manual
            lastFailure = f
            statusMessage = f.message
        }
    }

    static let paceOnlyMessage = "Pace only (speech model unavailable)"
    static let languageNote = "Non-English script \u{2014} following your pace"

    /// Debug footer line (only shown with the `debugVoice` flag on).
    var debugFooterText: String {
        var s = "#\(transcriptCount) L\(cursorLine) \u{00B7} \(lastTranscript.suffix(40))"
        if effectiveStrategy == .hybrid { s += " P\(Int(pacer.position))" }
        return s
    }

    var pacerPosition: Double { pacer.position }
    var paceRate: Double { pacer.wordsPerSecond }

    // MARK: Debug log (opt-in)

    private static var debugLogURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Teleprompter/voice-debug.log")
    }

    private func openDebugLog() {
        guard debugVoice else { return }
        closeDebugLog()
        let url = Self.debugLogURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); debugLog = h }
    }

    private func closeDebugLog() {
        try? debugLog?.close()
        debugLog = nil
    }

    private func writeDebug(_ u: TranscriptUpdate) {
        guard let debugLog else { return }
        let t = String(format: "%.2f", clock() - voiceStartedAt)
        let line = "\(t) \(u.isFinal ? "FINAL   " : "volatile") \(u.text)\n"
        try? debugLog.write(contentsOf: Data(line.utf8))
    }

    var footerText: String {
        if let statusMessage { return statusMessage }
        switch (mode, voiceState) {
        case (.manual, _): return "Manual \u{2014} \u{2303}\u{2325}\u{2191}/\u{2193} to move"
        case (.voice, .idle): return "Paused \u{2014} \u{2303}\u{2325}P to listen"
        case (.voice, .preparing): return "Preparing\u{2026}"
        case (.voice, .listening): return "Listening"
        }
    }

    // MARK: Persistence

    private func save(_ key: String, _ value: Any) { defaults.set(value, forKey: key) }

    private static var scriptURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Teleprompter/last-script.txt")
    }

    private static func loadSavedScript() -> String? {
        guard let s = try? String(contentsOf: scriptURL, encoding: .utf8),
              !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return s
    }

    private static func saveScript(_ text: String) {
        let url = scriptURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
