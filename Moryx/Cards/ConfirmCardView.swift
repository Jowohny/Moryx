import SwiftUI

// MARK: - Tunables
private enum Tunables {
    static let kindLabel = "Waiting for you"
    /// Vertical gap between change rows.
    static let rowSpacing: CGFloat = 10
    /// Gap between a row's status icon and its text.
    static let iconGap: CGFloat = 10
    static let iconSize: CGFloat = 16
    static let textSize: CGFloat = 15
    /// Lines a long change may wrap to before truncating.
    static let rowLineLimit = 3
    /// Deletes and failed changes.
    static let deleteColor = Color(hex: 0xFF8A80)
    /// Gap between the Cancel and Confirm all buttons.
    static let buttonSpacing: CGFloat = 10
}

/// Confirm card: one row per waiting change (deletes in red), each with a status icon, and Confirm all / Cancel.
struct ConfirmCardView: View {
    let card: ConfirmCard
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}

    var body: some View {
        CardContainer(kind: Tunables.kindLabel) {
            Text(card.lines.count == 1 ? "1 change" : "\(card.lines.count) changes")
                .font(CardTunables.headlineFont)
                .foregroundStyle(.white)
            ScrollView {
                VStack(alignment: .leading, spacing: Tunables.rowSpacing) {
                    ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: Tunables.iconGap) {
                            icon(line.status)
                                .font(.system(size: Tunables.iconSize))
                                .contentTransition(.symbolEffect(.replace))
                            Text(line.text)
                                .font(.system(size: Tunables.textSize))
                                .foregroundStyle(line.kind == .delete ? Tunables.deleteColor : .white)
                                .lineLimit(Tunables.rowLineLimit)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .scrollIndicators(.hidden)
            if !card.resolved {
                HStack(spacing: Tunables.buttonSpacing) {
                    Button("Cancel", action: onCancel).buttonStyle(CardButtonStyle(kind: .ghost))
                    Button("Confirm all", action: onConfirm).buttonStyle(CardButtonStyle(kind: .primary))
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: card)
    }

    private func icon(_ status: ConfirmCard.Line.Status) -> some View {
        switch status {
        case .waiting: Image(systemName: "circle").foregroundStyle(CardTunables.dimColor)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.glacier)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Tunables.deleteColor)
        }
    }
}

#Preview {
    ConfirmCardView(card: ConfirmCard(id: UUID(), lines: [
        .init(text: "Add “Lunch with Sam” Tue 12:00–1:00 PM", kind: .change, status: .done),
        .init(text: "Delete “Dentist” Wed 3:00 PM (this event only)", kind: .delete, status: .waiting),
    ], resolved: false))
        .padding()
        .frame(height: 300)
        .background(.black)
}
