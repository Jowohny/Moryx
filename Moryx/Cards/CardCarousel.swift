import SwiftUI

// MARK: - Tunables
enum CardCarouselTunables {
    /// Card width as a fraction of the screen width (the rest shows a peek of the next card).
    static let widthFraction: CGFloat = 0.84
    static let cardHeight: CGFloat = 300
    static let spacing: CGFloat = 12
    /// Gap (pt) between the tool steps and the cards.
    static let gapBelowSteps: CGFloat = 8
    static let dotSize: CGFloat = 6
    static let dotsTopPadding: CGFloat = 12
    /// Cards shrink (never below this) when the full height would reach the text box at the bottom.
    static let minCardHeight: CGFloat = 200

    /// Card height that fits between `top` and the text box (`HarnessLayout.bottomReserve`), page dots included
    /// when there's more than one card; between `minCardHeight` and `cardHeight`.
    static func fittedHeight(top: CGFloat, screenHeight: CGFloat, multiple: Bool) -> CGFloat {
        let dots = multiple ? dotsTopPadding + dotSize : 0
        let room = screenHeight - HarnessLayout.bottomReserve - top - dots
        return min(max(room, minCardHeight), cardHeight)
    }
}

/// Horizontal, paging carousel of result cards, with page dots when there's more than one.
struct CardCarousel: View {
    let cards: [ResultCard]
    let width: CGFloat
    /// Card height: `CardCarouselTunables.fittedHeight` keeps the cards above the text box.
    var height: CGFloat = CardCarouselTunables.cardHeight

    @State private var page: ResultCard.ID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private typealias T = CardCarouselTunables

    /// Only the centred card loops its scene (the first one until the user scrolls), and none under Reduce Motion.
    nonisolated static func mayLoop(_ id: ResultCard.ID, page: ResultCard.ID?, first: ResultCard.ID?, reduceMotion: Bool) -> Bool {
        !reduceMotion && id == (page ?? first)
    }

    var body: some View {
        let cardWidth = width * T.widthFraction
        VStack(spacing: T.dotsTopPadding) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: T.spacing) {
                    ForEach(cards) { card in
                        Self.cardView(card)
                            .frame(width: cardWidth, height: height)
                            .environment(\.cardMayLoop, Self.mayLoop(card.id, page: page, first: cards.first?.id,
                                                                      reduceMotion: reduceMotion))
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, (width - cardWidth) / 2, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .frame(height: height)

            if cards.count > 1 {
                HStack(spacing: T.dotSize) {
                    ForEach(cards) { card in
                        Circle()
                            .fill(.white.opacity(card.id == (page ?? cards.first?.id) ? 0.8 : 0.25))
                            .frame(width: T.dotSize, height: T.dotSize)
                    }
                }
            }
        }
        .animation(.spring(duration: 0.4, bounce: 0.1), value: cards)
    }

    /// The view for one card.
    @ViewBuilder
    static func cardView(_ card: ResultCard) -> some View {
        switch card.content {
        case .calendar(let data): CalendarCardView(card: data)
        case .emailDraft(let data): EmailDraftCardView(card: data)
        case .weather(let data): WeatherCardView(card: data)
        case .list(let data): ListCardView(card: data)
        case .travel(let data): TravelCardView(card: data)
        case .places(let data): PlacesCardView(card: data)
        case .contacts(let data): ContactsCardView(card: data)
        case .reminders(let data): RemindersCardView(card: data)
        case .timer(let data): TimerCardView(card: data)
        case .confirm(let data):
            ConfirmCardView(card: data,
                            onConfirm: { Task { await PendingChanges.shared.confirm(data.id) } },
                            onCancel: { PendingChanges.shared.cancel(data.id) })
        }
    }
}
