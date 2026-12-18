import MessageUI
import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Envelope art (design box 74×60), and the letter's bob height and period.
    static let envelopeWidth: CGFloat = 74, envelopeHeight: CGFloat = 60
    static let bobHeight: CGFloat = 10, bobSeconds = 3.2
    static let subjectMaxWidth: CGFloat = 220
    /// The "paper" the email body sits on.
    static let paperOpacity = 0.92
    static let paperCorner: CGFloat = 14
    static let textSize: CGFloat = 14
    static let bodyLineSpacing: CGFloat = 3
    /// Text: avatar size, how long the typing dots show, and the bubble.
    static let avatarSize: CGFloat = 36
    static let typingSeconds = 1.2
    static let bubble: UInt32 = 0x5D8BF0
    static let bubbleCorner: CGFloat = 18, bubbleTail: CGFloat = 6
}

/// Email or text draft card. The email is an envelope with its letter bobbing out and the body on paper; the text is
/// a Messages thread with typing dots and then the draft bubble. The button opens the system compose sheet filled in;
/// nothing is sent until the user taps Send there.
struct EmailDraftCardView: View {
    let card: EmailDraftCard

    @Environment(\.openURL) private var openURL
    @Environment(\.cardSettled) private var settled
    @State private var composing = false
    @State private var sent = false
    @State private var typed = false

    private var isEmail: Bool { card.channel == .email }

    var body: some View {
        CardContainer(kind: sent ? "Sent" : isEmail ? "Email draft" : "Message draft") {
            if isEmail { email } else { text }
            Button(isEmail ? "Review in Mail" : "Review in Messages", action: open)
                .buttonStyle(CardButtonStyle(kind: .primary))
                .disabled(sent)
        }
        .sheet(isPresented: $composing) {
            ComposeSheet(card: card) { sent = $0 }.ignoresSafeArea()
        }
    }

    // MARK: Email

    @ViewBuilder private var email: some View {
        HStack(alignment: .center, spacing: 12) {
            LoopClock { t in Envelope(t: t) }
                .frame(width: Tunables.envelopeWidth * 0.7, height: Tunables.envelopeHeight * 0.7)
            VStack(alignment: .leading, spacing: 6) {
                if !card.subject.isEmpty {
                    Text(card.subject).font(CardTunables.headlineFont).foregroundStyle(.white)
                        .lineLimit(1).frame(maxWidth: Tunables.subjectMaxWidth, alignment: .leading)
                }
                HStack(spacing: 6) {
                    SoftAvatar(name: card.recipient, size: 20)
                    Text(card.recipient).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                }
                .padding(.leading, 3).padding(.trailing, 10).padding(.vertical, 3)
                .background(.white.opacity(0.1), in: Capsule())
            }
        }
        // A long body scrolls on its paper; the button stays pinned at the bottom.
        CardScroll {
            Text(card.body)
                .font(.system(size: Tunables.textSize))
                .foregroundStyle(Palette.ink)
                .lineSpacing(Tunables.bodyLineSpacing)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .frame(minHeight: 44)
        .background(.white.opacity(Tunables.paperOpacity), in: .rect(cornerRadius: Tunables.paperCorner))
        .clipShape(.rect(cornerRadius: Tunables.paperCorner))
    }

    // MARK: Text

    @ViewBuilder private var text: some View {
        HStack(spacing: 10) {
            SoftAvatar(name: card.recipient, size: Tunables.avatarSize)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.recipient).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text("iMessage").font(.system(size: 12)).foregroundStyle(CardTunables.dimColor)
            }
        }
        CardScroll {
            HStack {
                Spacer(minLength: 40)
                if typed || settled {
                    Text(card.body)
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(hex: Tunables.bubble), in: UnevenRoundedRectangle(
                            topLeadingRadius: Tunables.bubbleCorner, bottomLeadingRadius: Tunables.bubbleCorner,
                            bottomTrailingRadius: Tunables.bubbleTail, topTrailingRadius: Tunables.bubbleCorner))
                        .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                } else {
                    LoopClock { t in TypingDots(t: t) }.frame(width: 54, height: 32)
                        .transition(.opacity)
                }
            }
        }
        .task {
            guard !typed else { return }
            try? await Task.sleep(for: .seconds(Tunables.typingSeconds))
            withAnimation(.spring(duration: 0.45, bounce: 0.35)) { typed = true }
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

/// An amber envelope with a letter bobbing up out of it.
private struct Envelope: View {
    let t: Double

    var body: some View {
        let rise = Tunables.bobHeight * CGFloat(0.5 + 0.5 * Loop.wave(t, Tunables.bobSeconds))
        Art(width: Tunables.envelopeWidth, height: Tunables.envelopeHeight) {
            box(4, 22, 66, 36, 6).fill(Color(hex: 0xE79A55))
            Group {
                box(13, 8, 48, 36, 4).fill(.white)
                ForEach(0..<3, id: \.self) { i in box(19, 15 + CGFloat(i) * 7, i == 2 ? 22 : 36, 3, 1.5).fill(Palette.deep.opacity(0.3)) }
            }
            .offset(y: 8 - rise)
            Path { p in
                p.move(to: .init(x: 4, y: 28)); p.addLine(to: .init(x: 37, y: 46)); p.addLine(to: .init(x: 70, y: 28))
                p.addLine(to: .init(x: 70, y: 52)); p.addQuadCurve(to: .init(x: 64, y: 58), control: .init(x: 70, y: 58))
                p.addLine(to: .init(x: 10, y: 58)); p.addQuadCurve(to: .init(x: 4, y: 52), control: .init(x: 4, y: 58))
                p.closeSubpath()
            }.fill(Palette.amber)
        }
    }
}

/// Three dots in a grey bubble, bouncing in turn.
private struct TypingDots: View {
    let t: Double

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(.white.opacity(0.7)).frame(width: 7, height: 7)
                    .offset(y: -3 * CGFloat(max(0, Loop.wave(t, 0.9, offset: -Double(i) * 0.15))))
            }
        }
        .frame(width: 54, height: 32)
        .background(.white.opacity(0.14), in: Capsule())
    }
}

/// Apple's Mail or Messages compose sheet, filled from the card. `done(true)` when the user sent it.
struct ComposeSheet: UIViewControllerRepresentable {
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
