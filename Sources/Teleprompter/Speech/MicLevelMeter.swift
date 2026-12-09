import AVFoundation

/// RMS level meter with fast attack / slow decay, output 0...1. Used only for the "speaking" dot.
struct MicLevelMeter {
    private var smoothed: Float = 0

    /// Returns the smoothed level (for the "speaking" dot) and the raw, unsmoothed level of this buffer.
    /// Pacing uses `raw`: the smoothed value decays for ~0.4 s after speech stops, which made the pace overshoot.
    mutating func process(_ buffer: AVAudioPCMBuffer) -> (smoothed: Float, raw: Float) {
        let rms = Self.rms(of: buffer)
        let db = 20 * log10(max(rms, 1e-7))
        let normalized = min(max((db + 50) / 50, 0), 1)
        smoothed = normalized > smoothed ? normalized : smoothed * 0.8 + normalized * 0.2
        return (smoothed, normalized)
    }

    static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        if let ch = buffer.floatChannelData {
            let p = ch[0]
            var sum: Float = 0
            for i in 0..<n { sum += p[i] * p[i] }
            return (sum / Float(n)).squareRoot()
        }
        if let ch = buffer.int16ChannelData {
            let p = ch[0]
            var sum: Float = 0
            for i in 0..<n { let v = Float(p[i]) / 32768; sum += v * v }
            return (sum / Float(n)).squareRoot()
        }
        return 0
    }
}
