import Foundation

struct TranscriptUpdate: Sendable, Equatable {
    let text: String
    let isFinal: Bool
}

enum SpeechFailure: Error, Sendable, Equatable {
    /// Mic permission denied or restricted.
    case micDenied
    /// Locale unsupported, or model install failed / offline.
    case modelUnavailable
    /// Restart budget exceeded, no input device, or engine would not start.
    case stopped

    var message: String {
        switch self {
        case .micDenied: "Microphone access off \u{2014} System Settings \u{203A} Privacy & Security \u{203A} Microphone"
        case .modelUnavailable: "Speech model unavailable \u{2014} manual mode"
        case .stopped: "Voice tracking stopped \u{2014} press \u{2303}\u{2325}V to retry"
        }
    }
}

enum SpeechEvent: Sendable {
    case transcript(TranscriptUpdate)
    /// 0...1 mic level for the "speaking" dot.
    /// `display` drives the dot (smoothed); `raw` is the unsmoothed level used for pacing (nil = use display).
    case level(Float, raw: Float? = nil)
    /// Speech model being installed; progress 0...1 when known.
    case preparing(Double?)
    case listening
    /// Non-fatal: no speech model, so only mic levels follow (hybrid pace keeps working).
    case transcriptionUnavailable
    case failure(SpeechFailure)
}

enum TranscriptionRequirement: Sendable {
    /// No model means failure (`.modelUnavailable`).
    case required
    /// No model means levels-only capture plus `.transcriptionUnavailable`.
    case optional
}

/// A source of live transcript updates. Everything is reported through `events`.
@MainActor
protocol SpeechSource: AnyObject {
    var events: AsyncStream<SpeechEvent> { get }
    func start(contextualStrings: [String], transcription: TranscriptionRequirement)
    /// Refreshes the contextual strings. Applied to the running session when the SDK allows, else at next start.
    func updateContext(contextualStrings: [String])
    func stop()
}
