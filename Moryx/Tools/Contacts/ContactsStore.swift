@preconcurrency import Contacts
import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let deniedMessage = "I don't have access to your contacts. You can turn it on in Settings › Privacy & Security › Contacts › Moryx."
    static let unknownIDMessage = "No contact with that id. Search the contacts again to get a fresh id."
    /// A misheard name still matches when every word sounds at least this close to a word of the contact's name…
    static let closeWordFloor = 0.5
    /// …and the words average at least this.
    static let closeAverage = 0.7
}

/// One contact, copied out of Contacts so it can cross actors.
nonisolated struct ContactInfo: Sendable {
    struct Labeled: Sendable { var label: String; var value: String }
    var id: String              // "c2": a short handle for the contact's identifier
    var name: String
    var company: String
    var phones: [Labeled]
    var emails: [Labeled]
    /// Month and day, and the year when it's known.
    var birthday: DateComponents?
    var address: String
    /// The contact's small photo, when they have one.
    var thumbnail: Data? = nil
}

/// What `create` and `update` write. Phones and emails are added; the rest replace what's there.
nonisolated struct ContactFields: Sendable {
    var name: String?
    var phone: String?
    var email: String?
    var company: String?
    var birthday: DateComponents?
}

/// The Contacts store behind an actor. Access is asked for the first time a tool runs.
actor ContactsStore {
    private let store = CNContactStore()
    /// Short ids per tool turn, like the calendar's: the 8B copies long ids badly.
    private var fullIDs: [String: String] = [:]
    private var shortIDs: [String: String] = [:]
    private var idsTurn: UUID?

    nonisolated static func requestAccess() async -> Bool {
        (try? await CNContactStore().requestAccess(for: .contacts)) ?? false
    }

    nonisolated static var statusText: String {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized, .limited: "allowed"
        case .notDetermined: "not asked yet"
        default: "denied"
        }
    }

    private func ensureAccess() async throws {
        if Self.statusText == "allowed" { return }
        guard (try? await store.requestAccess(for: .contacts)) == true else { throw ToolError.failed(Tunables.deniedMessage) }
    }

    /// Contacts whose name, phone number or email matches `query`, at most `limit`. With no exact name match,
    /// names that sound close (speech hears "Voo" for Vu, "Tapas" for Thapa), best first, with `close` set.
    func search(_ query: String, limit: Int) async throws -> (found: [ContactInfo], total: Int, close: Bool) {
        try await ensureAccess()
        let digits = query.filter(\.isNumber)
        let predicate: NSPredicate = if query.contains("@") {
            CNContact.predicateForContacts(matchingEmailAddress: query)
        } else if digits.count >= 3, digits.count * 2 >= query.filter({ !$0.isWhitespace }).count {
            CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: query))
        } else {
            CNContact.predicateForContacts(matchingName: query)
        }
        let all = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        if !all.isEmpty || query.contains("@") || digits.count >= 3 { return (all.prefix(limit).map(info), all.count, false) }
        var close: [(CNContact, Double)] = []
        try store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            let words = [c.givenName, c.middleName, c.familyName, c.nickname].flatMap { $0.split(separator: " ").map(String.init) }
            if let score = NameMatch.score(query, against: words) { close.append((c, score)) }
        }
        close.sort { $0.1 > $1.1 }
        return (close.prefix(limit).map { info($0.0) }, close.count, true)
    }

    func info(id: String) async throws -> ContactInfo { info(try await contact(id)) }

    func create(_ f: ContactFields) async throws -> ContactInfo {
        try await ensureAccess()
        let c = CNMutableContact()
        fill(c, with: f)
        let save = CNSaveRequest()
        save.add(c, toContainerWithIdentifier: nil)
        try store.execute(save)
        return info(c)
    }

    func update(id: String, _ f: ContactFields) async throws -> ContactInfo {
        guard let c = try await contact(id).mutableCopy() as? CNMutableContact else { throw ToolError.failed(Tunables.unknownIDMessage) }
        fill(c, with: f)
        let save = CNSaveRequest()
        save.update(c)
        try store.execute(save)
        return info(c)
    }

    func delete(id: String) async throws {
        guard let c = try await contact(id).mutableCopy() as? CNMutableContact else { throw ToolError.failed(Tunables.unknownIDMessage) }
        let save = CNSaveRequest()
        save.delete(c)
        try store.execute(save)
    }

    /// The long id behind a short one from this turn. A long id passes through, so Confirm after the turn still
    /// reaches the contact on its card.
    func fullID(_ id: String) throws -> String {
        syncTurn()
        if !id.hasPrefix("c") || Int(id.dropFirst()) == nil { return id }
        guard let full = fullIDs[id] else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return full
    }

    // MARK: Private

    private var keys: [CNKeyDescriptor] {
        [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)] + ([
            CNContactIdentifierKey, CNContactGivenNameKey, CNContactMiddleNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
            CNContactOrganizationNameKey,
            CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactBirthdayKey, CNContactPostalAddressesKey,
            CNContactThumbnailImageDataKey,
        ] as [CNKeyDescriptor])
    }

    private func contact(_ id: String) async throws -> CNContact {
        try await ensureAccess()
        do { return try store.unifiedContact(withIdentifier: try fullID(id), keysToFetch: keys) } catch let e as ToolError { throw e } catch {
            throw ToolError.failed(Tunables.unknownIDMessage)
        }
    }

    private func fill(_ c: CNMutableContact, with f: ContactFields) {
        if let name = f.name {
            // "Ana María Lopez" → given "Ana María", family "Lopez".
            var words = name.split(separator: " ").map(String.init)
            c.familyName = words.count > 1 ? words.removeLast() : ""
            c.givenName = words.joined(separator: " ")
        }
        if let phone = f.phone {
            c.phoneNumbers.append(CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: phone)))
        }
        if let email = f.email { c.emailAddresses.append(CNLabeledValue(label: CNLabelHome, value: email as NSString)) }
        if let company = f.company { c.organizationName = company }
        if let birthday = f.birthday { c.birthday = birthday }
    }

    private func syncTurn() {
        guard ToolTurn.id != idsTurn else { return }
        idsTurn = ToolTurn.id
        fullIDs = [:]
        shortIDs = [:]
    }

    private func info(_ c: CNContact) -> ContactInfo {
        syncTurn()
        let full = c.identifier
        let short = shortIDs[full] ?? "c\(shortIDs.count + 1)"
        shortIDs[full] = short
        fullIDs[short] = full
        func label(_ l: String?) -> String { l.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "" }
        let name = CNContactFormatter.string(from: c, style: .fullName) ?? ""
        return ContactInfo(id: short, name: name.isEmpty ? c.organizationName : name, company: c.organizationName,
                           phones: c.phoneNumbers.map { .init(label: label($0.label), value: $0.value.stringValue) },
                           emails: c.emailAddresses.map { .init(label: label($0.label), value: $0.value as String) },
                           birthday: c.birthday,
                           address: c.postalAddresses.first.map {
                               CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress)
                                   .replacingOccurrences(of: "\n", with: ", ")
                           } ?? "",
                           thumbnail: c.isKeyAvailable(CNContactThumbnailImageDataKey) ? c.thumbnailImageData : nil)
    }
}

/// How close a heard name is to a contact's: each heard word against its best name word, by spelling or by
/// a rough sound skeleton ("voo" and "vu" are both "v"; "tapas" and "thapa" are "tps" and "tp").
nonisolated enum NameMatch {
    /// nil when it isn't close; otherwise 0…1.
    static func score(_ heard: String, against name: [String]) -> Double? {
        let names = name.map { $0.lowercased() }.filter { !$0.isEmpty }
        let words = heard.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty, !names.isEmpty else { return nil }
        let scores = words.map { w in names.map { max(similarity(w, $0), similarity(skeleton(w), skeleton($0))) }.max() ?? 0 }
        let average = scores.reduce(0, +) / Double(scores.count)
        guard scores.allSatisfy({ $0 >= Tunables.closeWordFloor }), average >= Tunables.closeAverage else { return nil }
        return average
    }

    /// First letter, then consonants with h dropped and doubles collapsed.
    static func skeleton(_ w: String) -> String {
        guard let first = w.first else { return "" }
        var out = String(first)
        for c in w.dropFirst() where !"aeiouyh".contains(c) && c != out.last { out.append(c) }
        return out
    }

    /// 1 − edit distance / longer length.
    static func similarity(_ a: String, _ b: String) -> Double {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var prev = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let keep = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = keep
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count))
    }
}
