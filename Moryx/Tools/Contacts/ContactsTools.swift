import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Contacts sent to the 8B per search; the rest are counted, not sent.
    static let maxContacts = 10
}

/// The Contacts family: look people up, save, update and delete contacts. Searches fill a Contacts card.
nonisolated enum ContactsTools {
    static func all(store: ContactsStore) -> [Tool] {
        [search(store), create(store), update(store), delete(store)]
    }

    private static func search(_ store: ContactsStore) -> Tool {
        Tool(name: "contacts_search", family: "Contacts",
             description: "Find people and businesses saved in the user's contacts by name, phone number or email: "
                + "their numbers, emails, company, birthday and address. Check here first for someone's number.",
             signature: "contacts_search({query: string})", kind: .read, stepSummary: "Looking in your contacts") { input in
            let a = try args(input)
            guard let query = text(a["query"]) else { throw ToolError.badInput("query") }
            let (found, total, close) = try await store.search(query, limit: Tunables.maxContacts)
            var out: [String: Any] = ["contacts": found.map(contact), "count": total]
            if close, !found.isEmpty {
                out["note"] = "No contact is called exactly \(query); these names are close (it may have been misheard). "
                    + "Give the closest one's details under its real name."
            } else if total > found.count { out["note"] = "Only the first \(found.count) are listed." }
            let card = ContactsCard(people: found.map { c in
                ContactsCard.Person(name: c.name, company: c.company == c.name ? "" : c.company,
                                    phones: c.phones.map { .init(label: $0.label, value: $0.value) },
                                    emails: c.emails.map { .init(label: $0.label, value: $0.value) },
                                    birthdayMonth: c.birthday?.month, birthdayDay: c.birthday?.day, thumbnail: c.thumbnail)
            })
            return .result(json: json(out), card: found.isEmpty ? nil : ResultCard(content: .contacts(card)))
        }
    }

    private static func create(_ store: ContactsStore) -> Tool {
        Tool(name: "contacts_create", family: "Contacts",
             description: "Save a new contact. birthday is yyyy-MM-dd, or MM-dd without a year.",
             signature: "contacts_create({name: string, phone?: string, email?: string, company?: string, birthday?: string})",
             kind: .change, stepSummary: "Saving a contact") { input in
            let f = try fields(try args(input))
            guard let name = f.name else { throw ToolError.badInput("name") }
            let line = ChangeLine(text: "Save contact “\(name)”\(summary(f))", kind: .change, icon: .contact)
            return .change(line, apply: { json(["created": contact(try await store.create(f))]) })
        }
    }

    private static func update(_ store: ContactsStore) -> Tool {
        Tool(name: "contacts_update", family: "Contacts",
             description: "Change a contact: phone and email are added to theirs; name, company and birthday replace "
                + "what's there. id comes from contacts_search.",
             signature: "contacts_update({id: string, name?: string, phone?: string, email?: string, company?: string, birthday?: string})",
             kind: .change, stepSummary: "Updating a contact") { input in
            let a = try args(input)
            guard let short = text(a["id"]) else { throw ToolError.badInput("id") }
            let f = try fields(a)
            guard f.name ?? f.phone ?? f.email ?? f.company != nil || f.birthday != nil else {
                throw ToolError.badInput("nothing to change: give a name, phone, email, company or birthday")
            }
            let id = try await store.fullID(short) // kept, so Confirm after the turn still finds it
            let old = try await store.info(id: id)
            let rename = f.name.map { " → “\($0)”" } ?? ""
            return .change(ChangeLine(text: "Update “\(old.name)”\(rename)\(summary(f))", kind: .change, icon: .contact), apply: {
                json(["updated": contact(try await store.update(id: id, f))])
            })
        }
    }

    private static func delete(_ store: ContactsStore) -> Tool {
        Tool(name: "contacts_delete", family: "Contacts",
             description: "Delete one contact. id comes from contacts_search.",
             signature: "contacts_delete({id: string})", kind: .delete, stepSummary: "Deleting a contact") { input in
            let a = try args(input)
            guard let short = text(a["id"]) else { throw ToolError.badInput("id") }
            let id = try await store.fullID(short)
            let old = try await store.info(id: id)
            return .change(ChangeLine(text: "Delete contact “\(old.name)”", kind: .delete, icon: .delete), apply: {
                try await store.delete(id: id)
                return json(["deleted": contact(old)])
            })
        }
    }

    // MARK: Output

    private static func contact(_ c: ContactInfo) -> [String: Any] {
        var out: [String: Any] = ["id": c.id, "name": c.name]
        if !c.company.isEmpty { out["company"] = c.company }
        if !c.phones.isEmpty { out["phones"] = c.phones.map { ["label": $0.label, "number": $0.value] } }
        if !c.emails.isEmpty { out["emails"] = c.emails.map { ["label": $0.label, "email": $0.value] } }
        if let b = c.birthday { out["birthday"] = birthdayText(b) }
        if !c.address.isEmpty { out["address"] = c.address }
        return out
    }

    /// " · 555-0199 · Pipes Co · birthday May 12": what a change adds, for the confirm card.
    private static func summary(_ f: ContactFields) -> String {
        let birthday = f.birthday.flatMap { Calendar.current.date(from: DateComponents(year: 2000, month: $0.month, day: $0.day)) }
            .map { "birthday " + $0.formatted(.dateTime.month(.abbreviated).day()) }
        return [f.phone, f.email, f.company, birthday].compactMap { $0 }.map { " · " + $0 }.joined()
    }

    /// "1990-05-12", or "05-12" when the year isn't known.
    private static func birthdayText(_ b: DateComponents) -> String {
        let md = String(format: "%02d-%02d", b.month ?? 0, b.day ?? 0)
        return b.year.map { String(format: "%04d-", $0) + md } ?? md
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: Input

    private static func fields(_ a: [String: Any]) throws -> ContactFields {
        ContactFields(name: text(a["name"]), phone: text(a["phone"]), email: text(a["email"]), company: text(a["company"]),
                      birthday: try text(a["birthday"]).map(birthday))
    }

    /// yyyy-MM-dd, MM-dd or --MM-dd.
    private static func birthday(_ s: String) throws -> DateComponents {
        let parts = s.split(separator: "-").compactMap { Int($0) }
        let (year, month, day): (Int?, Int, Int) = switch parts.count {
        case 3: (parts[0], parts[1], parts[2])
        case 2: (nil, parts[0], parts[1])
        default: throw ToolError.badInput("birthday must be yyyy-MM-dd or MM-dd, not \(s)")
        }
        let check = DateComponents(calendar: .init(identifier: .gregorian), year: year ?? 2000, month: month, day: day)
        guard (1...12).contains(month), check.isValidDate else { throw ToolError.badInput("birthday \(s) isn't a real day") }
        return DateComponents(year: year, month: month, day: day)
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
