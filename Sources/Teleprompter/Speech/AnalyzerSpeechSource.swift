import AVFoundation
import Foundation
import Speech
import os

private let log = Logger(subsystem: "local.teleprompter", category: "speech")

/// Thrown for conditions worth a restart (0 Hz input right after a device change, engine start failure).
struct RestartableError: Error {}

/// Wraps an AVAudioEngine input tap. All real-time work happens here, off the main actor;
/// the only things crossing threads are Sendable stream continuations.
/// With no analyzer target it only meters levels (levels-only capture).
final class AudioCapture: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var processor: TapProcessor?

    /// One-shot flag for the converter's input block.
    private final class Once: @unchecked Sendable { var done = false }

    struct AnalyzerTarget {
        let format: AVAudioFormat
        let input: AsyncStream<AnalyzerInput>.Continuation
    }

    private final class TapProcessor: @unchecked Sendable {
        let converter: AVAudioConverter?
        let outFormat: AVAudioFormat?
        let ratio: Double
        let input: AsyncStream<AnalyzerInput>.Continuation?
        let onLevel: @Sendable (Float, Float) -> Void
        var meter = MicLevelMeter()
        var lastLevelSent = 0.0
        /// Touched on the tap thread only; read once after the engine has stopped.
        var converterErrors = 0

        init(converter: AVAudioConverter?, inFormat: AVAudioFormat, outFormat: AVAudioFormat?,
             input: AsyncStream<AnalyzerInput>.Continuation?, onLevel: @escaping @Sendable (Float, Float) -> Void) {
            self.converter = converter
            self.outFormat = outFormat
            self.ratio = (outFormat?.sampleRate ?? inFormat.sampleRate) / inFormat.sampleRate
            self.input = input
            self.onLevel = onLevel
        }

        func process(_ buffer: AVAudioPCMBuffer) {
            let level = meter.process(buffer)
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastLevelSent > 0.08 { lastLevelSent = now; onLevel(level.smoothed, level.raw) }

            guard let converter, let outFormat, let input else { return }
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
            let once = Once()
            nonisolated(unsafe) let src = buffer
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, outStatus in
                if once.done { outStatus.pointee = .noDataNow; return nil }
                once.done = true
                outStatus.pointee = .haveData
                return src
            }
            if status == .error { converterErrors += 1 }
            if status != .error, out.frameLength > 0 {
                input.yield(AnalyzerInput(buffer: out))
            }
        }
    }

    func start(analyzer: AnalyzerTarget?,
               onLevel: @escaping @Sendable (Float, Float) -> Void,
               onConfigurationChange: @escaping @Sendable () -> Void) throws {
        let node = engine.inputNode
        let inFormat = node.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw RestartableError() }
        var converter: AVAudioConverter?
        if let analyzer {
            guard let c = AVAudioConverter(from: inFormat, to: analyzer.format) else { throw RestartableError() }
            converter = c
        }
        let processor = TapProcessor(converter: converter, inFormat: inFormat, outFormat: analyzer?.format,
                                     input: analyzer?.input, onLevel: onLevel)
        self.processor = processor
        node.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { buffer, _ in
            processor.process(buffer)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onConfigurationChange() }
        engine.prepare()
        do { try engine.start() } catch {
            stop()
            throw RestartableError()
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let processor {
            log.info("capture stopped; converter errors: \(processor.converterErrors, privacy: .public)")
            self.processor = nil
        }
    }
}

/// SpeechAnalyzer + SpeechTranscriber (volatile results), fed from the mic. On-device only.
@MainActor
final class AnalyzerSpeechSource: SpeechSource {
    let events: AsyncStream<SpeechEvent>
    private let continuation: AsyncStream<SpeechEvent>.Continuation
    private var task: Task<Void, Never>?
    private var restartTimes: [Date] = []
    private var strings: [String] = []
    private var liveAnalyzer: SpeechAnalyzer?

    private let maxRestarts = 3
    private let restartWindow: TimeInterval = 60

    init() {
        let (s, c) = AsyncStream<SpeechEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        events = s
        continuation = c
    }

    func start(contextualStrings: [String], transcription: TranscriptionRequirement) {
        stop()
        restartTimes.removeAll()
        strings = contextualStrings
        task = Task { [weak self] in await self?.run(transcription: transcription) }
    }

    func stop() {
        task?.cancel()
        task = nil
        liveAnalyzer = nil
        continuation.yield(.level(0))
    }

    /// The new strings are used by any later (re)start. The SDK exposes `setContext` on a live analyzer,
    /// so it is tried best-effort on the running session too.
    func updateContext(contextualStrings: [String]) {
        strings = contextualStrings
        guard let analyzer = liveAnalyzer, !contextualStrings.isEmpty else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = contextualStrings
        Task { try? await analyzer.setContext(context) }
    }

    private func emit(_ e: SpeechEvent) { continuation.yield(e) }

    // MARK: Run loop

    private func run(transcription: TranscriptionRequirement) async {
        guard await Self.micAuthorized() else {
            if !Task.isCancelled { emit(.failure(.micDenied)) }
            return
        }
        if Task.isCancelled { return }
        var locale: Locale?
        do { locale = try await prepareModel() } catch {
            if Task.isCancelled { return }
            if transcription == .required { emit(.failure(.modelUnavailable)); return }
            log.error("speech model unavailable; levels-only capture")
            emit(.transcriptionUnavailable)
        }
        while !Task.isCancelled {
            do {
                if let locale { try await runSession(locale: locale) } else { try await runLevelsOnlySession() }
                if Task.isCancelled { return }
                // Session ended on its own (config change, results ended): restart.
            } catch is CancellationError {
                return
            } catch let failure as SpeechFailure {
                if !Task.isCancelled { emit(.failure(failure)) }
                return
            } catch {
                if Task.isCancelled { return }
            }
            if !registerRestart() { emit(.failure(.stopped)); return }
            // Give the audio system a moment (device switches report 0 Hz briefly).
            try? await Task.sleep(for: .milliseconds(400))
        }
    }

    /// Returns false when more than `maxRestarts` happened within `restartWindow`.
    private func registerRestart() -> Bool {
        let now = Date()
        restartTimes = restartTimes.filter { now.timeIntervalSince($0) < restartWindow }
        restartTimes.append(now)
        return restartTimes.count <= maxRestarts
    }

    private static func micAuthorized() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: Model

    private func prepareModel() async throws -> Locale {
        var resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        if resolved == nil { resolved = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = resolved else { throw SpeechFailure.modelUnavailable }

        let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [probe])
        if status == .unsupported { throw SpeechFailure.modelUnavailable }
        if status != .installed {
            emit(.preparing(nil))
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                let progress = request.progress
                let poller = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.emit(.preparing(progress.fractionCompleted))
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                }
                defer { poller.cancel() }
                try await request.downloadAndInstall()
            }
        }
        return locale
    }

    // MARK: Sessions

    private enum SessionEnd: Sendable { case configurationChange, resultsEnded, error }

    private func runSession(locale: Locale) async throws {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !strings.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = strings
            try? await analyzer.setContext(context) // best effort
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw SpeechFailure.modelUnavailable
        }
        log.info("locale \(locale.identifier, privacy: .public), format \(String(describing: format), privacy: .public)")
        try await analyzer.prepareToAnalyze(in: format)

        let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        let (endStream, endContinuation) = AsyncStream<SessionEnd>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let events = continuation

        let capture = AudioCapture()
        var resultsTask: Task<Void, Never>?

        func cleanup() async {
            liveAnalyzer = nil
            resultsTask?.cancel()
            capture.stop()
            inputContinuation.finish()
            endContinuation.finish()
            await analyzer.cancelAndFinishNow()
        }

        do {
            try await analyzer.start(inputSequence: inputStream)
            try capture.start(
                analyzer: .init(format: format, input: inputContinuation),
                onLevel: { events.yield(.level($0, raw: $1)) },
                onConfigurationChange: { endContinuation.yield(.configurationChange) }
            )
            liveAnalyzer = analyzer
            emit(.listening)
            resultsTask = Task { [weak self] in
                var first = true
                do {
                    for try await result in transcriber.results {
                        if first { first = false; log.info("first result arrived (final: \(result.isFinal, privacy: .public))") }
                        let text = String(result.text.characters)
                        self?.emit(.transcript(TranscriptUpdate(text: text, isFinal: result.isFinal)))
                    }
                    endContinuation.yield(.resultsEnded)
                } catch {
                    if !Task.isCancelled {
                        log.error("results loop threw: \(String(describing: error), privacy: .public)")
                        endContinuation.yield(.error)
                    }
                }
            }
            for await end in endStream {
                if end == .error { throw RestartableError() }
                break
            }
            await cleanup()
            try Task.checkCancellation()
        } catch {
            await cleanup()
            throw error
        }
    }

    /// Mic levels only: keeps the pace follower working when no speech model is available.
    private func runLevelsOnlySession() async throws {
        let (endStream, endContinuation) = AsyncStream<SessionEnd>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let events = continuation
        let capture = AudioCapture()
        func cleanup() {
            capture.stop()
            endContinuation.finish()
        }
        do {
            try capture.start(
                analyzer: nil,
                onLevel: { events.yield(.level($0, raw: $1)) },
                onConfigurationChange: { endContinuation.yield(.configurationChange) }
            )
            emit(.listening)
            for await _ in endStream { break }
            cleanup()
            try Task.checkCancellation()
        } catch {
            cleanup()
            throw error
        }
    }
}
