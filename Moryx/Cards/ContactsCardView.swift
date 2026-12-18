import MessageUI
import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// The big avatar and its halo pulse.
    static let avatarSize: CGFloat = 62
    /// With several people the big avatar shrinks to make room for the picker.
    static let avatarSizeMany: CGFloat = 46
    static let haloSeconds = 2.6, haloScale: CGFloat = 1.35
    static let nameFont = Font.system(size: 22, weight: .semibold)
    /// Action buttons: tint opacity behind each, corner radius, height.
    static let actionTint = 0.16
    static let actionCorner: CGFloat = 16
    static let actionHeight: CGFloat = 46
    /// Several people: how many avatars in the picker row, and their size.
    static let maxPicker = 5
    static let pickerSize: CGFloat = 30
    static let detailLabelFont = Font.system(size: 12)
    static let detailValueFont = Font.system(size: 14, weight: .medium)
}

/// A contact: their photo or initials, Call / Message / Email, and their number, email and birthday.
/// With several matches a row of avatars picks which one is shown.
struct ContactsCardView: View {
    let card: ContactsCard
    var now: Date = .now
    @State private var selected = 0
    @State private var compose: EmailDraftCard?
    @Environment(\.openURL) private var openURL

    private var person: ContactsCard.Person { card.people[min(selected, card.people.count - 1)] }
    private var avatarSize: CGFloat { card.people.count > 1 ? Tunables.avatarSizeMany : Tunables.avatarSize }

    var body: some View {
        CardContainer(kind: card.people.count > 1 ? "Contacts · \(card.people.count) people" : "Contacts") {
            if card.people.count > 1 { picker }
            HStack(spacing: 14) {
                LoopClock { t in
                    let p = Loop.phase(t, Tunables.haloSeconds)
                    ZStack {
                        Circle().stroke(Palette.glacier, lineWidth: 2)
                            .scaleEffect(1 + (Tunables.haloScale - 1) * p).opacity(0.7 * (1 - p))
                        SoftAvatar(name: person.name, thumbnail: person.thumbnail, size: avatarSize)
                    }
                }
                .frame(width: avatarSize, height: avatarSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name).font(Tunables.nameFont).foregroundStyle(.white).lineLimit(1)
                    if !person.company.isEmpty {
                        Text(person.company).font(CardTunables.detailFont).foregroundStyle(CardTunables.dimColor).lineLimit(1)
                    }
                }
            }
            .id(selected)
            .transition(.opacity)
            if !Self.actions(for: person).isEmpty {
                HStack(spacing: 8) {
                    ForEach(Self.actions(for: person), id: \.self) { action in actionButton(action) }
                }
            }
            CardScroll {
                VStack(alignment: .leading, spacing: 6) {
                if let phone = Self.bestPhone(person) { detail(phone.label.isEmpty ? "phone" : phone.label, phone.value) }
                if let email = person.emails.first { detail(email.label.isEmpty ? "email" : email.label, email.value) }
                if let m = person.birthdayMonth, let d = person.birthdayDay {
                    detail("birthday", "🎂 " + CardFacts.birthdayText(month: m, day: d, now: now))
                }
                }
            }
        }
        .sheet(item: $compose) { draft in ComposeSheet(card: draft) { _ in }.ignoresSafeArea() }
    }

    enum Action: Hashable { case call, message, email }

    /// The buttons a person gets: no number hides Call and Message, no email hides Email.
    static func actions(for p: ContactsCard.Person) -> [Action] {
        (p.phones.isEmpty ? [] : [.call, .message]) + (p.emails.isEmpty ? [] : [.email])
    }

    /// The first mobile number, or the first number.
    static func bestPhone(_ p: ContactsCard.Person) -> ContactsCard.Labeled? {
        p.phones.first { $0.label.localizedCaseInsensitiveContains("mobile") || $0.label.localizedCaseInsensitiveContains("iphone") }
            ?? p.phones.first
    }

    private func actionButton(_ action: Action) -> some View {
        let (title, icon, tint): (String, String, Color) = switch action {
        case .call: ("Call", "phone.fill", Palette.sage)
        case .message: ("Message", "message.fill", Palette.glacier)
        case .email: ("Email", "envelope.fill", Palette.amber)
        }
        return Button { perform(action) } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: Tunables.actionHeight)
            .background(tint.opacity(Tunables.actionTint), in: .rect(cornerRadius: Tunables.actionCorner))
        }
        .buttonStyle(PressStyle())
    }

    private func perform(_ action: Action) {
        switch action {
        case .call:
            let digits = (Self.bestPhone(person)?.value ?? "").filter { $0.isNumber || $0 == "+" }
            if let url = URL(string: "tel:\(digits)") { openURL(url) }
        case .message:
            guard let phone = Self.bestPhone(person)?.value else { return }
            let draft = EmailDraftCard(subject: "", recipient: person.name, body: "", channel: .message, addresses: [phone])
            if MFMessageComposeViewController.canSendText() { compose = draft }
            else if let url = URL(string: "sms:\(phone.filter { $0.isNumber || $0 == "+" })") { openURL(url) }
        case .email:
            guard let email = person.emails.first?.value else { return }
            let draft = EmailDraftCard(subject: "", recipient: person.name, body: "", channel: .email, addresses: [email])
            if MFMailComposeViewController.canSendMail() { compose = draft }
            else if let url = URL(string: "mailto:\(email)") { openURL(url) }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label.lowercased()).font(Tunables.detailLabelFont).foregroundStyle(CardTunables.dimColor)
            Spacer(minLength: 10)
            Text(value).font(Tunables.detailValueFont).foregroundStyle(.white).lineLimit(1)
        }
    }

    /// Up to five people; tapping one shows them.
    private var picker: some View {
        HStack(spacing: 12) {
            ForEach(Array(card.people.prefix(Tunables.maxPicker).enumerated()), id: \.offset) { i, p in
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { selected = i }
                } label: {
                    VStack(spacing: 3) {
                        SoftAvatar(name: p.name, thumbnail: p.thumbnail, size: Tunables.pickerSize)
                            .overlay(Circle().stroke(Palette.glacier, lineWidth: i == selected ? 2 : 0).padding(-3))
                        Text(p.name.split(separator: " ").first.map(String.init) ?? p.name)
                            .font(.system(size: 11, weight: i == selected ? .semibold : .regular))
                            .foregroundStyle(i == selected ? .white : CardTunables.dimColor).lineLimit(1)
                    }
                    .frame(maxWidth: 52)
                }
                .buttonStyle(PressStyle())
            }
        }
    }
}

extension EmailDraftCard: Identifiable {
    var id: String { channel.rawValue + addresses.joined() }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

#Preview {
    LoopPreview { _ in
        ContactsCardView(card: ContactsCard(people: [
            .init(name: "Dana Park", company: "Pipes Co", phones: [.init(label: "mobile", value: "(408) 555-0199")],
                  emails: [.init(label: "work", value: "dana@pipes.co")], birthdayMonth: 5, birthdayDay: 12, thumbnail: nil),
            .init(name: "Dana Lee", company: "", phones: [], emails: [], birthdayMonth: nil, birthdayDay: nil, thumbnail: nil),
        ]))
        .frame(height: 360)
    }
    .padding()
    .background(.black)
}
