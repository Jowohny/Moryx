import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Delay between one row (or pin) arriving and the next.
    static let stagger: Double = 0.1
    /// How long a row takes to arrive, and how far it rises.
    static let entranceDuration: Double = 0.55
    static let entranceRise: CGFloat = 8
}

extension EnvironmentValues {
    /// True only for the card centred in the carousel, with Reduce Motion off: only that card's scene loops.
    @Entry var cardMayLoop: Bool = false
}

/// Hands its content the scene time in seconds. Frozen at 0 (the rest pose) when the card may not loop, so a
/// still card costs no frames.
struct LoopClock<Content: View>: View {
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.cardMayLoop) private var mayLoop

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: !mayLoop)) { context in
            content(mayLoop ? context.date.timeIntervalSinceReferenceDate : 0)
        }
    }
}

/// Scene-time helpers: `wave(t, period)` swings −1…1, `phase(t, period)` runs 0…1 and wraps.
enum Loop {
    static func wave(_ t: Double, _ period: Double, offset: Double = 0) -> Double {
        sin((t + offset) / period * 2 * .pi)
    }
    static func phase(_ t: Double, _ period: Double, offset: Double = 0) -> Double {
        let p = ((t + offset) / period).truncatingRemainder(dividingBy: 1)
        return p < 0 ? p + 1 : p
    }
}

/// Rows and pins arrive one after another: a fade with a small rise (just the fade under Reduce Motion).
private struct CardEntrance: ViewModifier {
    let index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : Tunables.entranceRise)
            .onAppear {
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: Tunables.entranceDuration)
                    .delay(Double(index) * Tunables.stagger)) { shown = true }
            }
    }
}

extension View {
    func cardEntrance(index: Int) -> some View { modifier(CardEntrance(index: index)) }
}
