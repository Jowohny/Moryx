import MessageUI
import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Font size for the recipient and body text.
    static let textSize: CGFloat = 14
    /// Extra spacing between wrapped body lines.
    static let bodyLineSpacing: CGFloat = 4
    /// White opacity of the body text.
    static let bodyOpacity: Double = 0.8
}

/// Email or text draft card: subject (email only), recipient, body preview, and a button that opens the system
/// compose sheet filled in. Nothing is sent until the user taps Send there.
struct EmailDraftCardView: View {
    let card: EmailDraftCard

    @Environment(\.openURL) private var openURL
    @State private var composing = false
    @State private var sent = false

    private var isEmail: Bool { card.channel == .email }

    var body: some View {
        CardContainer(kind: sent ? "Sent" : isEmail ? "Email draft" : "Message draft") {
            if isEmail, !card.subject.isEmpty {
                Text(card.subject)
                    .font(CardTunables.headlineFont)
                    .foregroundStyle(.white)
            }
            Text("To \(card.recipient)")
                .font(.system(size: Tunables.textSize))
                .foregroundStyle(CardTunables.dimColor)
            // A long body scrolls inside the card; the button stays pinned at the bottom.
            ScrollView {
                Text(card.body)
                    .font(.system(size: Tunables.textSize))
                    .foregroundStyle(.white.opacity(Tunables.bodyOpacity))
                    .lineSpacing(Tunables.bodyLineSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            Button(isEmail ? "Review in Mail" : "Review in Messages", action: open)
                .buttonStyle(CardButtonStyle(kind: .primary))
                .disabled(sent)
        }
        .sheet(isPresented: $composing) {
            ComposeSheet(card: card) { sent = $0 }.ignoresSafeArea()
        }
    }

    /// The in-app compose sheet; without a Mail account or iMessage, the Mail or Messages app instead.
    private func open() {
        if isEmail ? MFMailComposeViewController.canSendMail() : MFMessageComposeViewController.canSendText() {
            composing = true
        } else if let url = fallbackURL {
            openURL(url)
        }
    }

    private var fallbackURL: URL? {
        let to = card.addresses.joined(separator: ",")
        var c = URLComponents()
        c.scheme = isEmail ? "mailto" : "sms"
        c.path = to
        c.queryItems = isEmail ? [.init(name: "subject", value: card.subject), .init(name: "body", value: card.body)]
            : [.init(name: "body", value: card.body)]
        return c.url
    }
}

/// Apple's Mail or Messages compose sheet, filled from the card. `done(true)` when the user sent it.
private struct ComposeSheet: UIViewControllerRepresentable {
    let card: EmailDraftCard
    let done: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator { sent in done(sent); dismiss() } }

    func makeUIViewController(context: Context) -> UIViewController {
        switch card.channel {
        case .email:
            let vc = MFMailComposeViewController()
            vc.mailComposeDelegate = context.coordinator
            vc.setToRecipients(card.addresses)
            vc.setSubject(card.subject)
            vc.setMessageBody(card.body, isHTML: false)
            return vc
        case .message:
            let vc = MFMessageComposeViewController()
            vc.messageComposeDelegate = context.coordinator
            vc.recipients = card.addresses
            vc.body = card.body
            return vc
        }
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate, MFMessageComposeViewControllerDelegate {
        let finish: (Bool) -> Void
        init(finish: @escaping (Bool) -> Void) { self.finish = finish }

        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult,
                                   error: Error?) {
            finish(result == .sent)
        }

        func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            finish(result == .sent)
        }
    }
}

#Preview {
    EmailDraftCardView(card: EmailDraftCard(
        subject: "Running late",
        recipient: "Sam Lee",
        body: "Hey Sam — my review is running over, so I'll be about 15 minutes late to dinner. Order the gyoza without me.",
        addresses: ["sam@example.com"]))
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
}
