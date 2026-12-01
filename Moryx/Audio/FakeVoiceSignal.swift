import Foundation

/// Simulated voice levels (0...1) for testing the sphere without talking, and for the speaking
/// state until real text-to-speech exists.
nonisolated enum FakeVoiceSignal {
    /// Syllables grouped into phrases with pauses in between.
    static func listening(t: Double) -> Double {
        let phrase = max(0, sin(t * 0.9))
        return phrase * max(0, sin(t * 7.3) * 0.6 + sin(t * 12.1) * 0.4) * 0.9
    }

    /// A steadier, voice-like envelope for Moryx talking back.
    static func speaking(t: Double) -> Double {
        let phrase = max(0, sin(t * 0.7 + 1))
        return phrase * (0.35 + 0.35 * abs(sin(t * 6.1)) + 0.2 * abs(sin(t * 15.7)))
    }
}
