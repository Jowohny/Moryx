import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The clipboard art (design box 58×66), and how often its pencil taps.
    static let artWidth: CGFloat = 58, artHeight: CGFloat = 66
    static let tapSeconds = 2.8
    /// Checkbox size, ring opacity, and how long the tick takes to draw.
    static let checkSize: CGFloat = 22
    static let ringOpacity = 0.35
    static let tickSeconds = 0.5
    /// Due chip tints.
    static let soonTint = 0.18, laterTint = 0.08
    static let rowSpacing: CGFloat = 10
    /// How far a failed tap shakes.
    static let shakeDistance: CGFloat = 6
}

/// Reminders: a clipboard with a tapping pencil, "{n} left", and rows you can tick off right on the card.
struct RemindersCardView: View {
    let card: RemindersCard
    var now: Date = .now
    /// Done state the user set by tapping, by reminder id (wins over the card's until the next result).
    @State private var toggled: [String: Bool] = [:]
    @State private var shaking: String?

    private func isDone(_ item: RemindersCard.Item) -> Bool { toggled[item.id] ?? item.done }

    var body: some View {
        let left = card.items.filter { !isDone($0) }.count
        CardContainer(kind: "Reminders · \(card.list)") {
            HStack(spacing: 12) {
                LoopClock { t in Clipboard(t: t) }
                    .frame(width: Tunables.artWidth, height: Tunables.artHeight)
                Text(left == 0 && !card.items.isEmpty ? "All done" : "\(left) left")
                    .font(CardTunables.headlineFont).foregroundStyle(.white)
                    .contentTransition(.numericText())
            }
            CardScroll {
                VStack(alignment: .leading, spacing: Tunables.rowSpacing) {
                    ForEach(Array(card.items.enumerated()), id: \.element.id) { i, item in
                        row(item).cardEntrance(index: i + 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func row(_ item: RemindersCard.Item) -> some View {
        let done = isDone(item)
        return HStack(spacing: 10) {
            Button { toggle(item) } label: { Checkbox(done: done) }
                .buttonStyle(PressStyle())
                .accessibilityLabel(done ? "Mark not done" : "Mark done")
            Text(item.title)
                .font(.system(size: 15, weight: .medium))
                .strikethrough(done, color: CardTunables.dimColor)
                .foregroundStyle(done ? CardTunables.dimColor : .white)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let due = item.due { dueChip(due, hasTime: item.dueHasTime) }
        }
        .modifier(Shake(amount: shaking == item.id ? 1 : 0))
        .animation(.easeOut(duration: 0.2), value: done)
    }

    private func dueChip(_ due: Date, hasTime: Bool) -> some View {
        let soon = CardFacts.dueIsSoon(due, now: now)
        return Text(RemindersTools.whenText(due, hasTime: hasTime))
            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .foregroundStyle(soon ? Palette.amber : CardTunables.dimColor)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((soon ? Palette.amber.opacity(Tunables.soonTint) : .white.opacity(Tunables.laterTint)), in: Capsule())
            .lineLimit(1)
    }

    /// Flips the box straight away, then writes it; on failure it springs back and shakes.
    private func toggle(_ item: RemindersCard.Item) {
        let target = !isDone(item)
        toggled[item.id] = target
        Task {
            do {
                _ = try await RemindersStore.shared.setCompleted(fullID: item.id, target)
            } catch {
                withAnimation(.spring(duration: 0.4, bounce: 0.4)) { toggled[item.id] = !target }
                withAnimation(.linear(duration: 0.4)) { shaking = item.id }
                try? await Task.sleep(for: .milliseconds(450))
                shaking = nil
            }
        }
    }
}

/// A round checkbox: a faint ring, filled sage with a tick that draws itself when done.
private struct Checkbox: View {
    let done: Bool

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(Tunables.ringOpacity), lineWidth: 1.5)
            Circle().fill(Palette.sage).scaleEffect(done ? 1 : 0.4).opacity(done ? 1 : 0)
            Path { p in
                p.move(to: .init(x: 6.5, y: 11.5)); p.addLine(to: .init(x: 9.8, y: 14.6)); p.addLine(to: .init(x: 15.8, y: 7.8))
            }
            .trim(from: 0, to: done ? 1 : 0)
            .stroke(Palette.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            .animation(.easeOut(duration: Tunables.tickSeconds), value: done)
        }
        .frame(width: Tunables.checkSize, height: Tunables.checkSize)
        .animation(.spring(duration: 0.35, bounce: 0.35), value: done)
        .contentShape(Rectangle().inset(by: -8))
    }
}

/// One horizontal shake as `amount` goes 0 → 1.
private struct Shake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat { get { amount } set { amount = newValue } }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: Tunables.shakeDistance * sin(amount * .pi * 4), y: 0))
    }
}

/// A clipboard with lines and a pencil that taps it.
private struct Clipboard: View {
    let t: Double

    var body: some View {
        let p = Loop.phase(t, Tunables.tapSeconds)
        // Two quick taps at the start of each period.
        let tap = p < 0.16 ? abs(sin(p / 0.16 * 2 * .pi)) : 0
        Art(width: Tunables.artWidth, height: Tunables.artHeight) {
            box(4, 6, 44, 58, 8).fill(LinearGradient.soft(0xC9DAFF, 0x7E9BE0))
            box(8, 12, 36, 48, 5).fill(.white)
            box(16, 2, 20, 9, 3).fill(Palette.deep)
            ForEach(0..<4, id: \.self) { i in
                let y = 22 + CGFloat(i) * 9
                Circle().stroke(Palette.deep.opacity(0.5), lineWidth: 1.2).frame(width: 5, height: 5).position(x: 15, y: y)
                box(20, y - 1.5, i == 3 ? 12 : 18, 3, 1.5).fill(Palette.deep.opacity(0.25))
            }
            Group {
                box(-3, -24, 6, 28, 2).fill(Palette.amber)
                Path { q in q.move(to: .init(x: -3, y: 4)); q.addLine(to: .init(x: 3, y: 4)); q.addLine(to: .init(x: 0, y: 10)); q.closeSubpath() }
                    .fill(Palette.cream)
                box(-3, -27, 6, 4, 1.5).fill(Palette.deep)
            }
            .rotationEffect(.degrees(28), anchor: .topLeading)
            .offset(x: 46, y: 34 - 4 * tap)
        }
    }
}

#Preview {
    LoopPreview { _ in
        RemindersCardView(card: RemindersCard(list: "Groceries", items: [
            .init(id: "a", title: "Milk", due: .now.addingTimeInterval(3600), dueHasTime: true, done: false),
            .init(id: "b", title: "Bread", due: nil, dueHasTime: false, done: true),
            .init(id: "c", title: "Call the plumber", due: .now.addingTimeInterval(86400 * 2), dueHasTime: false, done: false),
        ]))
        .frame(height: 320)
    }
    .padding()
    .background(.black)
}
