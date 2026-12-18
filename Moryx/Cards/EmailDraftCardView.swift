import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Font size for the recipient and body text.
    static let textSize: CGFloat = 14
    /// Extra spacing between wrapped body lines.
    static let bodyLineSpacing: CGFloat = 4
    /// White opacity of the body text.
    static let bodyOpacity: Double = 0.8
    /// Gap between the Edit and Send buttons.
    static let buttonSpacing: CGFloat = 10
}

/// Email draft result card: subject, recipient, body preview, and Edit / Send actions.
struct EmailDraftCardView: View {
    let card: EmailDraftCard
    var onEdit: () -> Void = {}
    var onSend: () -> Void = {}

    var body: some View {
        CardContainer(kind: "Email draft") {
            Text(card.subject)
                .font(CardTunables.headlineFont)
                .foregroundStyle(.white)
            Text("To \(card.recipient)")
                .font(.system(size: Tunables.textSize))
                .foregroundStyle(CardTunables.dimColor)
            // A long body scrolls inside the card; the buttons stay pinned at the bottom.
            ScrollView {
                Text(card.body)
                    .font(.system(size: Tunables.textSize))
                    .foregroundStyle(.white.opacity(Tunables.bodyOpacity))
                    .lineSpacing(Tunables.bodyLineSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            HStack(spacing: Tunables.buttonSpacing) {
                Button("Edit", action: onEdit).buttonStyle(CardButtonStyle(kind: .ghost))
                Button("Send", action: onSend).buttonStyle(CardButtonStyle(kind: .primary))
            }
        }
    }
}

#Preview {
    EmailDraftCardView(card: EmailDraftCard(
        subject: "Running late",
        recipient: "Sam Lee",
        body: "Hey Sam — my review is running over, so I'll be about 15 minutes late to dinner. Order the gyoza without me."))
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
}
