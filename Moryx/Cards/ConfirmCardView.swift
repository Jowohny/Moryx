import SwiftUI

// MARK: - Tunables
private enum Tunables {
    static let kindLabel = "Waiting for you"
    static let rowSpacing: CGFloat = 8
    /// Each change sits on a faint row with an icon tile.
    static let rowOpacity = 0.06
    static let rowCorner: CGFloat = 16
    static let tileSize: CGFloat = 32
    static let tileTint = 0.2
    static let textSize: CGFloat = 15
    /// Lines a long change may wrap to before truncating.
    static let rowLineLimit = 3
    /// Failed changes.
    static let failColor = Color(hex: 0xFF8A80)
    /// On Confirm all, lines tick over this far apart.
    static let tickStagger = 0.35
    static let doneText = "All done ✓"
    static let buttonSpacing: CGFloat = 10
}

/// Confirm card: one row per waiting change, each with an icon tile, and Confirm all / Cancel. On confirm each line
/// turns into a sage tick in turn with a little sparkle, and the buttons give way to "All done ✓".
struct ConfirmCardView: View {
    let card: ConfirmCard
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}

    private var allDone: Bool { card.resolved && card.lines.allSatisfy { $0.status == .done } }

    var body: some View {
        CardContainer(kind: Tunables.kindLabel) {
            Text(card.lines.count == 1 ? "1 change" : "\(card.lines.count) changes")
                .font(CardTunables.headlineFont)
                .foregroundStyle(.white)
            CardScroll {
                VStack(alignment: .leading, spacing: Tunables.rowSpacing) {
                    ForEach(Array(card.lines.enumerated()), id: \.offset) { i, line in
                        ChangeRow(line: line, index: i).cardEntrance(index: i + 1)
                    }
                }
            }
            ZStack {
                if !card.resolved {
                    HStack(spacing: Tunables.buttonSpacing) {
                        Button("Cancel", action: onCancel).buttonStyle(CardButtonStyle(kind: .ghost))
                        Button("Confirm all", action: onConfirm).buttonStyle(CardButtonStyle(kind: .primary))
                    }
                    .transition(.opacity)
                } else if allDone {
                    Text(Tunables.doneText)
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.sage)
                        .frame(maxWidth: .infinity).padding(.vertical, CardTunables.buttonVerticalPadding)
                        .transition(.opacity.animation(.easeOut(duration: 0.3).delay(Double(card.lines.count) * Tunables.tickStagger)))
                }
            }
        }
        .animation(.easeOut(duration: 0.2), value: card)
    }
}

/// One change: icon tile, text, and its status — a dashed ring while waiting, a sage tick (with sparkles) once done.
private struct ChangeRow: View {
    let line: ConfirmCard.Line
    let index: Int
    @Environment(\.cardSettled) private var settled
    /// The status shown, which follows the real one after this row's turn in the stagger.
    @State private var shown: ConfirmCard.Line.Status?
    @State private var burst = false

    var body: some View {
        let status = shown ?? line.status
        HStack(spacing: 10) {
            LoopClock { t in ChangeTile(icon: line.icon, waiting: status == .waiting, t: t) }
                .frame(width: Tunables.tileSize, height: Tunables.tileSize)
            Text(line.text)
                .font(.system(size: Tunables.textSize))
                .foregroundStyle(status == .failed || line.kind == .delete ? Tunables.failColor : .white)
                .lineLimit(Tunables.rowLineLimit)
            Spacer(minLength: 4)
            ZStack {
                switch status {
                case .waiting:
                    Circle().stroke(CardTunables.dimColor, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                case .done:
                    Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(Palette.sage)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                    Sparkles(on: burst)
                case .failed:
                    Image(systemName: "xmark.circle.fill").resizable().foregroundStyle(Tunables.failColor)
                }
            }
            .frame(width: 20, height: 20)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(.white.opacity(Tunables.rowOpacity), in: .rect(cornerRadius: Tunables.rowCorner))
        .onAppear { shown = line.status }
        .onChange(of: line.status) { _, new in
            guard new == .done, !settled else { shown = new; return }
            Task {
                try? await Task.sleep(for: .seconds(Double(index) * Tunables.tickStagger))
                withAnimation(.spring(duration: 0.4, bounce: 0.45)) { shown = new }
                withAnimation(.easeOut(duration: 0.6)) { burst = true }
            }
        }
    }
}

/// Three dots flying out of the tick: amber, glacier, sage.
private struct Sparkles: View {
    let on: Bool

    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                let a = Double(i) * 2 * .pi / 3 - .pi / 2
                Circle().fill([Palette.amber, Palette.glacier, Palette.sage][i]).frame(width: 4, height: 4)
                    .offset(x: on ? 16 * cos(a) : 0, y: on ? 16 * sin(a) : 0)
                    .opacity(on ? 0 : 1)
            }
        }
        .opacity(on ? 1 : 0)
        .allowsHitTesting(false)
    }
}

/// The icon tile for a kind of change, on a 20% tint of its colour.
private struct ChangeTile: View {
    let icon: ChangeIcon
    let waiting: Bool
    let t: Double

    var body: some View {
        let tint: Color = switch icon {
        case .event, .other: Palette.glacier
        case .reminder, .delete: Palette.amber
        case .timer, .alarm: Palette.cream
        case .contact: Palette.sage
        }
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(tint.opacity(Tunables.tileTint))
            glyph(tint)
        }
    }

    @ViewBuilder private func glyph(_ tint: Color) -> some View {
        switch icon {
        case .event:
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 3).stroke(tint, lineWidth: 1.8).frame(width: 16, height: 15).offset(y: 2)
                Rectangle().fill(tint).frame(width: 16, height: 4).offset(y: 2)
                Image(systemName: "plus").font(.system(size: 8, weight: .heavy)).foregroundStyle(tint).offset(y: 7)
            }
            .frame(width: 16, height: 18)
        case .reminder:
            // Wobbles while it waits.
            Image(systemName: "bell.fill").font(.system(size: 14)).foregroundStyle(tint)
                .rotationEffect(.degrees(waiting ? 12 * Loop.wave(t, 0.8) : 0), anchor: .top)
        case .timer: Image(systemName: "hourglass").font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
        case .alarm: Image(systemName: "alarm").font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
        case .contact: Image(systemName: "person.crop.circle").font(.system(size: 16)).foregroundStyle(tint)
        case .delete: Image(systemName: "minus").font(.system(size: 14, weight: .heavy)).foregroundStyle(tint)
        case .other: Image(systemName: "pencil").font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
        }
    }
}

#Preview {
    LoopPreview { _ in
        ConfirmCardView(card: ConfirmCard(id: UUID(), lines: [
            .init(text: "Add “Lunch with Sam” Tue 12:00–1:00 PM", kind: .change, status: .waiting, icon: .event),
            .init(text: "Remind “Milk” tomorrow 9 AM", kind: .change, status: .waiting, icon: .reminder),
            .init(text: "Delete “Dentist” Wed 3:00 PM (this event only)", kind: .delete, status: .waiting, icon: .delete),
        ], resolved: false))
        .frame(height: 300)
    }
    .padding()
    .background(.black)
}
