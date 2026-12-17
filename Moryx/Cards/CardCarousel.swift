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
}

/// Horizontal, paging carousel of result cards, with page dots when there's more than one.
struct CardCarousel: View {
    let cards: [ResultCard]
    let width: CGFloat

    @State private var page: ResultCard.ID?
    private typealias T = CardCarouselTunables

    var body: some View {
        let cardWidth = width * T.widthFraction
        VStack(spacing: T.dotsTopPadding) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: T.spacing) {
                    ForEach(cards) { card in
                        cardView(card)
                            .frame(width: cardWidth, height: T.cardHeight)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, (width - cardWidth) / 2, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $page)
            .scrollIndicators(.hidden)
            .frame(height: T.cardHeight)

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

    @ViewBuilder
    private func cardView(_ card: ResultCard) -> some View {
        switch card.content {
        case .calendar(let data): CalendarCardView(card: data)
        case .emailDraft(let data): EmailDraftCardView(card: data)
        case .weather(let data): WeatherCardView(card: data)
        case .list(let data): ListCardView(card: data)
        case .confirm(let data):
            ConfirmCardView(card: data,
                            onConfirm: { Task { await PendingChanges.shared.confirm(data.id) } },
                            onCancel: { PendingChanges.shared.cancel(data.id) })
        }
    }
}
