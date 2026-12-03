import SwiftUI

// MARK: - Tunables
/// Shared look of every result card (style A: Glass).
enum CardTunables {
    static let cornerRadius: CGFloat = 26
    static let padding: CGFloat = 18
    /// Card fill and hairline edge (white at these opacities over black).
    static let fillOpacity: Double = 0.06
    static let hairlineOpacity: Double = 0.08
    /// Vertical gap between rows inside a card.
    static let spacing: CGFloat = 10

    // Typography
    static let kindFont = Font.system(size: 13)
    static let headlineFont = Font.system(size: 22, weight: .semibold)
    static let bodyFont = Font.system(size: 15)
    static let detailFont = Font.system(size: 13)
    static let dimColor = Color(hex: 0x8A90A0)

    // Buttons
    static let buttonCornerRadius: CGFloat = 14
    static let buttonVerticalPadding: CGFloat = 11
    static let ghostButtonOpacity: Double = 0.08
}

/// Glass card shell: small "kind" label on top (e.g. "Calendar · Today"), then the card's content.
struct CardContainer<Content: View>: View {
    let kind: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: CardTunables.spacing) {
            Text(kind)
                .font(CardTunables.kindFont)
                .foregroundStyle(CardTunables.dimColor)
            content
        }
        .padding(CardTunables.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(CardTunables.fillOpacity),
                    in: .rect(cornerRadius: CardTunables.cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: CardTunables.cornerRadius)
            .strokeBorder(.white.opacity(CardTunables.hairlineOpacity)))
    }
}

/// Full-width card button. `.primary` = Glacier fill, `.ghost` = faint white fill.
struct CardButtonStyle: ButtonStyle {
    enum Kind { case primary, ghost }
    var kind: Kind = .ghost

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(kind == .primary ? Color.black : .white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, CardTunables.buttonVerticalPadding)
            .background(kind == .primary ? Palette.glacier : .white.opacity(CardTunables.ghostButtonOpacity),
                        in: .rect(cornerRadius: CardTunables.buttonCornerRadius))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
