import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// What the 8B is told after a draft, so it doesn't claim the message went out.
    static let draftNote = "The draft is on a card. Nothing is sent until the user reviews it and taps Send."
}

/// The Messages family: email and text drafts. Recipients come from contacts (or are typed addresses); the card
/// opens Apple's compose sheet, where the user sends it. Moryx never sends anything itself.
nonisolated enum MessagesTools {
    static func all(contacts: ContactsStore) -> [Tool] { [email(contacts), message(contacts)] }

    private static func email(_ contacts: ContactsStore) -> Tool {
        Tool(name: "email_draft", family: "Messages",
             description: "Write an email for the user to review and send. to is contact names or email addresses. "
                + "It isn't sent until they tap Send.",
             signature: "email_draft({to: string | string[], subject: string, body: string})", kind: .read,
             stepSummary: "Drafting an email") { input in
            let a = try args(input)
            guard let body = text(a["body"]) else { throw ToolError.badInput("body") }
            let subject = text(a["subject"]) ?? ""
            let (names, addresses) = try await recipients(a["to"], email: true, contacts: contacts)
            let card = EmailDraftCard(subject: subject, recipient: names.joined(separator: ", "), body: body,
                                      channel: .email, addresses: addresses)
            return .result(json: json(["draft": "email", "to": names, "subject": subject, "note": Tunables.draftNote]),
                           card: ResultCard(content: .emailDraft(card)))
        }
    }

    private static func message(_ contacts: ContactsStore) -> Tool {
        Tool(name: "message_draft", family: "Messages",
             description: "Write a text message (iMessage or SMS) for the user to review and send. to is contact names "
                + "or phone numbers. It isn't sent until they tap Send.",
             signature: "message_draft({to: string | string[], body: string})", kind: .read,
             stepSummary: "Drafting a message") { input in
            let a = try args(input)
            guard let body = text(a["body"]) else { throw ToolError.badInput("body") }
            let (names, addresses) = try await recipients(a["to"], email: false, contacts: contacts)
            let card = EmailDraftCard(subject: "", recipient: names.joined(separator: ", "), body: body,
                                      channel: .message, addresses: addresses)
            return .result(json: json(["draft": "message", "to": names, "note": Tunables.draftNote]),
                           card: ResultCard(content: .emailDraft(card)))
        }
    }

    // MARK: Recipients

    /// Display names and addresses. A typed email or phone number passes through; a name must match one contact
    /// that has an email (or a phone number, for texts).
    private static func recipients(_ value: Any?, email: Bool, contacts: ContactsStore) async throws -> ([String], [String]) {
        let wanted: [String] = switch value {
        case let list as [String]: list.compactMap(text)
        case let one as String: text(one).map { [$0] } ?? []
        default: []
        }
        guard !wanted.isEmpty else { throw ToolError.badInput("to") }
        var names: [String] = [], addresses: [String] = []
        for who in wanted {
            if email ? who.contains("@") : isPhoneNumber(who) {
                names.append(who); addresses.append(who); continue
            }
            let (found, _, close) = try await contacts.search(who, limit: 5)
            let distinct = Dictionary(grouping: found, by: \.name)
            guard let match = distinct.count == 1 ? found.first : found.first(where: { !close && $0.name.caseInsensitiveCompare(who) == .orderedSame }) else {
                if found.isEmpty { throw ToolError.badInput("no contact called \(who): ask the user for their \(email ? "email" : "number")") }
                throw ToolError.badInput("\(who) could be \(distinct.keys.sorted().joined(separator: " or ")): ask which one")
            }
            let address = email ? match.emails.first?.value
                : (match.phones.first { $0.label.localizedCaseInsensitiveContains("mobile") || $0.label.localizedCaseInsensitiveContains("iphone") }
                   ?? match.phones.first)?.value
            guard let address else {
                throw ToolError.badInput("\(match.name) has no \(email ? "email address" : "phone number") in contacts: ask the user for it")
            }
            names.append(match.name); addresses.append(address)
        }
        return (names, addresses)
    }

    /// "+1 555 0123", "(213) 555-0142": mostly digits.
    private static func isPhoneNumber(_ s: String) -> Bool {
        let digits = s.filter(\.isNumber).count
        return digits >= 3 && s.allSatisfy { $0.isNumber || " +-().".contains($0) }
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func args(_ input: String) throws -> [String: Any] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func text(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
}
