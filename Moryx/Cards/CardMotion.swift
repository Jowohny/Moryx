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
    /// Entrances start finished (snapshots and previews of the end state).
    @Entry var cardSettled: Bool = false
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
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.cardSettled) private var settled

    func body(content: Content) -> some View {
        let shown = appeared || settled
        return content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : Tunables.entranceRise)
            .onAppear {
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: Tunables.entranceDuration)
                    .delay(Double(index) * Tunables.stagger)) { appeared = true }
            }
    }
}

extension View {
    func cardEntrance(index: Int) -> some View { modifier(CardEntrance(index: index)) }
}

/// A card's scrolling middle: long content scrolls inside the card so buttons stay pinned. Snapshots
/// (`cardSettled`) get a plain stack, since ImageRenderer doesn't draw scroll views.
struct CardScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.cardSettled) private var settled

    var body: some View {
        if settled {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        } else {
            ScrollView { content }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
        }
    }
}
