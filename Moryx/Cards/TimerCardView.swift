import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The countdown ring: size, stroke, track.
    static let ringSize: CGFloat = 150
    static let ringStroke: CGFloat = 12
    static let trackOpacity = 0.08
    static let ringStart: UInt32 = 0xFFE7C7, ringEnd: UInt32 = 0xFFB35C
    static let timeFont = Font.system(size: 30, weight: .light).monospacedDigit()
    /// The hourglass (design box 44×70) and how long a grain of sand takes to fall.
    static let glassWidth: CGFloat = 44, glassHeight: CGFloat = 70
    static let sandSeconds = 1.0
    /// The alarm clock wobbles this far, this often.
    static let wobbleDegrees = 6.0, wobbleSeconds = 0.9
    static let addSeconds: TimeInterval = 60
    static let shakeDistance: CGFloat = 6
}

/// A live timer or alarm: a ring counting down (or a wobbling alarm clock), with Pause / Resume and +1 min.
/// Taps talk to AlarmKit straight away; when the time has passed the ring fills sage and says "Done".
struct TimerCardView: View {
    let card: TimerCard
    /// The card after the user's taps (pause, resume, +1 min); starts as the tool's card.
    @State private var live: TimerCard?
    @State private var shaking: String?

    private var current: TimerCard { live ?? card }

    /// The time has passed (and the timer isn't paused).
    static func isDone(_ c: TimerCard, now: Date) -> Bool { !c.paused && c.fireDate <= now }

    /// How much of the timer is left, 0…1.
    static func remainingShare(_ c: TimerCard, now: Date) -> Double {
        guard c.total > 0 else { return 0 }
        let left = c.paused ? (c.remainingWhenPaused ?? c.total) : c.fireDate.timeIntervalSince(now)
        return min(max(left / c.total, 0), 1)
    }

    var body: some View {
        CardContainer(kind: current.kind == .timer ? "Timer · \(current.label)" : "Alarm · \(current.label)") {
            LoopClock { t in
                let now = t == 0 ? Date.now : Date(timeIntervalSinceReferenceDate: t)
                let done = Self.isDone(current, now: now)
                HStack(spacing: 16) {
                    if current.kind == .timer {
                        ring(now: now, done: done)
                        Hourglass(t: t, running: !done && !current.paused)
                            .frame(width: Tunables.glassWidth, height: Tunables.glassHeight)
                    } else {
                        AlarmClock(t: t)
                            .frame(width: 84, height: 84)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(current.fireDate.formatted(.dateTime.hour().minute()))
                                .font(.system(size: 34, weight: .light)).monospacedDigit().foregroundStyle(.white)
                            Text(done ? "Done" : current.fireDate.formatted(.relative(presentation: .named)))
                                .font(CardTunables.detailFont).foregroundStyle(done ? Palette.sage : CardTunables.dimColor)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if current.kind == .timer && !Self.isDone(current, now: .now) {
                HStack(spacing: 10) {
                    Button(current.paused ? "Resume" : "Pause") { pauseOrResume() }
                        .buttonStyle(CardButtonStyle(kind: .ghost))
                        .modifier(TimerShake(amount: shaking == "pause" ? 1 : 0))
                    Button("+1 min") { addMinute() }
                        .buttonStyle(CardButtonStyle(kind: .ghost))
                        .modifier(TimerShake(amount: shaking == "add" ? 1 : 0))
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: current)
    }

    private func ring(now: Date, done: Bool) -> some View {
        let share = done ? 1 : Self.remainingShare(current, now: now)
        return ZStack {
            Circle().stroke(.white.opacity(Tunables.trackOpacity), lineWidth: Tunables.ringStroke)
            Circle()
                .trim(from: 0, to: share)
                .stroke(done ? AnyShapeStyle(Palette.sage)
                             : AnyShapeStyle(AngularGradient(colors: [Color(hex: Tunables.ringStart), Color(hex: Tunables.ringEnd)],
                                                             center: .center, startAngle: .zero, endAngle: .degrees(360 * share))),
                        style: StrokeStyle(lineWidth: Tunables.ringStroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Group {
                    if done {
                        Text("Done").foregroundStyle(Palette.sage)
                    } else if current.paused {
                        Text(Duration.seconds(current.remainingWhenPaused ?? current.total).formatted(.time(pattern: .minuteSecond)))
                    } else {
                        Text(timerInterval: now...max(current.fireDate, now), countsDown: true)
                    }
                }
                .font(Tunables.timeFont).foregroundStyle(.white)
                Text("of " + Duration.seconds(current.total).formatted(.time(pattern: .minuteSecond)))
                    .font(.system(size: 12)).foregroundStyle(CardTunables.dimColor)
            }
        }
        .padding(Tunables.ringStroke / 2)
        .frame(width: Tunables.ringSize, height: Tunables.ringSize)
    }

    private func pauseOrResume() {
        var next = current
        let wasPaused = next.paused
        if wasPaused {
            next.fireDate = .now.addingTimeInterval(next.remainingWhenPaused ?? 0)
            next.remainingWhenPaused = nil
        } else {
            next.remainingWhenPaused = max(next.fireDate.timeIntervalSinceNow, 0)
        }
        next.paused.toggle()
        let before = current
        live = next
        Task {
            do {
                if wasPaused { try await AlarmsStore.shared.resume(id: before.alarmID) }
                else { try await AlarmsStore.shared.pause(id: before.alarmID) }
            } catch { await failed(back: before, button: "pause") }
        }
    }

    private func addMinute() {
        let before = current
        let left = before.paused ? (before.remainingWhenPaused ?? 0) : max(before.fireDate.timeIntervalSinceNow, 0)
        let seconds = left + Tunables.addSeconds
        Task {
            do {
                let info = try await AlarmsStore.shared.restart(id: before.alarmID, seconds: seconds, label: before.label)
                var next = before
                next.alarmID = info.fullID
                next.total = before.total + Tunables.addSeconds
                next.fireDate = info.firesAt ?? .now.addingTimeInterval(seconds)
                next.paused = false
                next.remainingWhenPaused = nil
                live = next
            } catch { await failed(back: before, button: "add") }
        }
    }

    @MainActor private func failed(back: TimerCard, button: String) async {
        live = back
        withAnimation(.linear(duration: 0.4)) { shaking = button }
        try? await Task.sleep(for: .milliseconds(450))
        shaking = nil
    }
}

/// One horizontal shake as `amount` goes 0 → 1.
private struct TimerShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: Tunables.shakeDistance * sin(amount * .pi * 4), y: 0))
    }
}

/// An hourglass with sand falling through the neck while it runs.
private struct Hourglass: View {
    let t: Double
    let running: Bool

    var body: some View {
        Art(width: Tunables.glassWidth, height: Tunables.glassHeight) {
            box(4, 0, 36, 6, 3).fill(Palette.deep)
            box(4, 64, 36, 6, 3).fill(Palette.deep)
            Path { p in
                p.move(to: .init(x: 8, y: 6)); p.addLine(to: .init(x: 36, y: 6))
                p.addQuadCurve(to: .init(x: 24, y: 35), control: .init(x: 36, y: 26))
                p.addQuadCurve(to: .init(x: 36, y: 64), control: .init(x: 36, y: 44))
                p.addLine(to: .init(x: 8, y: 64))
                p.addQuadCurve(to: .init(x: 20, y: 35), control: .init(x: 8, y: 44))
                p.addQuadCurve(to: .init(x: 8, y: 6), control: .init(x: 8, y: 26))
            }
            .stroke(.white.opacity(0.5), lineWidth: 2)
            // Sand: a shrinking heap on top, a growing one below.
            Path { p in p.move(to: .init(x: 13, y: 18)); p.addLine(to: .init(x: 31, y: 18)); p.addLine(to: .init(x: 22, y: 31)); p.closeSubpath() }
                .fill(Palette.amber)
            Path { p in p.move(to: .init(x: 10, y: 62)); p.addQuadCurve(to: .init(x: 34, y: 62), control: .init(x: 22, y: 44)); p.closeSubpath() }
                .fill(Palette.amber)
            if running {
                ForEach(0..<3, id: \.self) { i in
                    let p = Loop.phase(t, Tunables.sandSeconds, offset: Double(i) / 3)
                    box(21, 33 + 22 * p, 2, 4, 1).fill(Palette.amber.opacity(1 - p * 0.6))
                }
            }
        }
    }
}

/// A soft alarm clock that wobbles while it rings.
private struct AlarmClock: View {
    let t: Double

    var body: some View {
        Art(width: 84, height: 84) {
            ForEach([20.0, 64.0], id: \.self) { x in dot(x, 18, 11).fill(Palette.amber) }
            Path { p in
                p.move(to: .init(x: 26, y: 70)); p.addLine(to: .init(x: 19, y: 80))
                p.move(to: .init(x: 58, y: 70)); p.addLine(to: .init(x: 65, y: 80))
            }.stroke(Palette.deep, style: StrokeStyle(lineWidth: 6, lineCap: .round))
            dot(42, 46, 32).fill(LinearGradient.soft(0xC9DAFF, 0x7E9BE0))
            dot(42, 46, 25).fill(Palette.cream)
            Path { p in p.move(to: .init(x: 42, y: 46)); p.addLine(to: .init(x: 42, y: 30)); p.move(to: .init(x: 42, y: 46)); p.addLine(to: .init(x: 53, y: 52)) }
                .stroke(Palette.ink, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            dot(42, 46, 3).fill(Palette.amber)
        }
        .rotationEffect(.degrees(Tunables.wobbleDegrees * Loop.wave(t, Tunables.wobbleSeconds)))
    }
}

#Preview {
    LoopPreview { _ in
        VStack {
            TimerCardView(card: TimerCard(kind: .timer, label: "Pasta", total: 600, fireDate: .now.addingTimeInterval(420),
                                          alarmID: UUID().uuidString, paused: false, remainingWhenPaused: nil))
            .frame(height: 300)
        }
    }
    .padding()
    .background(.black)
}
