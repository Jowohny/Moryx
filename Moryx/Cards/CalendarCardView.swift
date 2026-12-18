import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Width of the coloured bar on the left of each event.
    static let barWidth: CGFloat = 3
    /// Gap between the bar and the event text.
    static let barGap: CGFloat = 10
    /// Vertical gap between event rows.
    static let rowSpacing: CGFloat = 10
    /// Opacity of the bar on every event after the first.
    static let laterBarOpacity: Double = 0.4
}

/// Day-agenda result card: headline, one row per event, and an "Open Calendar" button.
struct CalendarCardView: View {
    let card: CalendarCard
    var onOpenCalendar: () -> Void = {}

    var body: some View {
        CardContainer(kind: "Calendar · \(card.dayLabel)") {
            Text(card.headline)
                .font(CardTunables.headlineFont)
                .foregroundStyle(.white)
            // Long days scroll inside the card; the button stays pinned at the bottom.
            ScrollView {
                VStack(alignment: .leading, spacing: Tunables.rowSpacing) {
                    ForEach(Array(card.events.enumerated()), id: \.offset) { index, event in
                        HStack(spacing: Tunables.barGap) {
                            Palette.glacier.opacity(index == 0 ? 1 : Tunables.laterBarOpacity)
                                .frame(width: Tunables.barWidth)
                            VStack(alignment: .leading) {
                                Text(event.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(event.detail)
                                    .font(CardTunables.detailFont)
                                    .foregroundStyle(CardTunables.dimColor)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            Button("Open Calendar", action: onOpenCalendar)
                .buttonStyle(CardButtonStyle(kind: .ghost))
        }
    }
}

#Preview {
    CalendarCardView(card: CalendarCard(
        dayLabel: "Today",
        headline: "2 events left",
        events: [
            .init(title: "Design review", detail: "2:00 – 2:45 PM · Room B"),
            .init(title: "Dinner with Sam", detail: "7:30 PM · Ramen Nagi"),
        ]))
        .padding()
        .background(.black)
}
