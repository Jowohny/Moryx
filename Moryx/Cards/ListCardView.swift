import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Most rows shown before collapsing the rest into "+N more".
    static let maxRows = 5
    /// Checkbox side length and corner radius.
    static let checkboxSize: CGFloat = 18
    static let checkboxCorner: CGFloat = 6
    /// Checkbox outline width and white opacity when not done.
    static let checkboxStroke: CGFloat = 1.5
    static let checkboxStrokeOpacity: Double = 0.35
    /// Checkmark symbol size inside the checkbox.
    static let checkmarkSize: CGFloat = 10
    /// Gap between checkbox and text.
    static let rowSpacing: CGFloat = 10
    /// Vertical padding of each row.
    static let rowPadding: CGFloat = 8
    /// Divider line white opacity between rows.
    static let dividerOpacity: Double = 0.07
    /// Toggle animation duration.
    static let toggleDuration: Double = 0.15
}

/// Checklist card: tap a row to tick it off.
struct ListCardView: View {
    let card: ListCard
    var onToggle: (ListCard.Item.ID) -> Void = { _ in }

    @State private var items: [ListCard.Item]

    init(card: ListCard, onToggle: @escaping (ListCard.Item.ID) -> Void = { _ in }) {
        self.card = card
        self.onToggle = onToggle
        _items = State(initialValue: card.items)
    }

    var body: some View {
        CardContainer(kind: "List · \(card.title)") {
            Text("\(items.count) items")
                .font(CardTunables.headlineFont)
                .foregroundStyle(.white)
            // Rows scroll inside the card when they don't fit.
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(items.prefix(Tunables.maxRows).enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle().fill(.white.opacity(Tunables.dividerOpacity)).frame(height: 1)
                        }
                        Button { toggle(item.id) } label: { row(item) }
                            .buttonStyle(.plain)
                    }
                }
                if items.count > Tunables.maxRows {
                    Text("+\(items.count - Tunables.maxRows) more")
                        .font(CardTunables.detailFont)
                        .foregroundStyle(CardTunables.dimColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func row(_ item: ListCard.Item) -> some View {
        HStack(spacing: Tunables.rowSpacing) {
            RoundedRectangle(cornerRadius: Tunables.checkboxCorner)
                .fill(item.done ? Palette.glacier : .clear)
                .strokeBorder(.white.opacity(item.done ? 0 : Tunables.checkboxStrokeOpacity),
                              lineWidth: Tunables.checkboxStroke)
                .frame(width: Tunables.checkboxSize, height: Tunables.checkboxSize)
                .overlay {
                    if item.done {
                        Image(systemName: "checkmark")
                            .font(.system(size: Tunables.checkmarkSize, weight: .bold))
                            .foregroundStyle(.black)
                    }
                }
            Text(item.text)
                .font(CardTunables.bodyFont)
                .foregroundStyle(item.done ? CardTunables.dimColor : .white)
                .strikethrough(item.done)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Tunables.rowPadding)
        .contentShape(.rect)
    }

    private func toggle(_ id: ListCard.Item.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: Tunables.toggleDuration)) { items[i].done.toggle() }
        onToggle(id)
    }
}

#Preview {
    ListCardView(card: ListCard(title: "Groceries", items: [
        .init(text: "Eggs", done: true),
        .init(text: "Oat milk"),
        .init(text: "Spinach"),
        .init(text: "Coffee beans"),
    ]))
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}
