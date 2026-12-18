import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Reminders listed to the 8B per call; the rest are counted, not sent.
    static let maxReminders = 50
}

/// The Reminders family: list, add, complete and delete reminders. Results fill a List card.
nonisolated enum RemindersTools {
    static func all(store: RemindersStore) -> [Tool] {
        [list(store), create(store), complete(store), delete(store)]
    }

    private static func list(_ store: RemindersStore) -> Tool {
        Tool(name: "reminders_list", family: "Reminders",
             description: "List the user's reminders and to-dos (open ones unless include_completed), soonest due first. "
                + "Optionally only one list, or only those due before a date.",
             signature: "reminders_list({list?: string, due_before?: string, include_completed?: boolean})", kind: .read,
             stepSummary: "Checking your reminders") { input in
            let a = try args(input)
            let list = nonEmpty(a["list"])
            let dueBefore = try optionalDate(a, "due_before", endOfDay: true)
            let found = try await store.reminders(list: list, dueBefore: dueBefore,
                                                  includeCompleted: a["include_completed"] as? Bool ?? false)
            let shown = Array(found.prefix(Tunables.maxReminders))
            var out: [String: Any] = ["reminders": shown.map(reminder), "count": found.count]
            if found.count > shown.count { out["note"] = "Only the first \(shown.count) are listed." }
            if list == nil { out["lists"] = try await store.listNames() }
            let card = ListCard(title: list ?? "Reminders",
                                items: shown.map { .init(text: cardText($0), done: $0.completed) })
            return .result(json: json(out), card: ResultCard(content: .list(card)))
        }
    }

    private static func create(_ store: RemindersStore) -> Tool {
        Tool(name: "reminders_create", family: "Reminders",
             description: "Add a reminder or to-do. due is a date (a whole day) or a date and time (it alerts then). "
                + "Without list it goes in the default list.",
             signature: "reminders_create({title: string, due?: string, list?: string, notes?: string})", kind: .change,
             stepSummary: "Adding a reminder") { input in
            let a = try args(input)
            guard let title = nonEmpty(a["title"]) else { throw ToolError.badInput("title") }
            let dueText = nonEmpty(a["due"])
            let due = try optionalDate(a, "due")
            let hasTime = dueText?.contains(where: { $0 == "T" || $0 == " " || $0 == ":" }) ?? false
            let list = nonEmpty(a["list"]), notes = nonEmpty(a["notes"])
            if let list { _ = try await store.listNames().first { $0.localizedCaseInsensitiveContains(list) }
                .orThrow(ToolError.badInput("no reminder list called \(list)")) }
            let when = due.map { " · " + whenText($0, hasTime: hasTime) } ?? ""
            let line = ChangeLine(text: "Remind “\(title)”\(when)\(list.map { " in \($0)" } ?? "")", kind: .change)
            return .change(line, apply: {
                let made = try await store.create(title: title, due: due, dueHasTime: hasTime, list: list, notes: notes)
                return json(["created": reminder(made)])
            })
        }
    }

    private static func complete(_ store: RemindersStore) -> Tool {
        Tool(name: "reminders_complete", family: "Reminders",
             description: "Mark one reminder done. id comes from reminders_list.",
             signature: "reminders_complete({id: string})", kind: .change, stepSummary: "Completing a reminder") { input in
            let a = try args(input)
            guard let short = nonEmpty(a["id"]) else { throw ToolError.badInput("id") }
            let id = try await store.fullID(short) // kept, so Confirm after the turn still finds it
            let old = try await store.info(id: id)
            guard !old.completed else { throw ToolError.badInput("“\(old.title)” is already done") }
            return .change(ChangeLine(text: "Complete “\(old.title)”", kind: .change), apply: {
                json(["completed": reminder(try await store.complete(id: id))])
            })
        }
    }

    private static func delete(_ store: RemindersStore) -> Tool {
        Tool(name: "reminders_delete", family: "Reminders",
             description: "Delete one reminder. id comes from reminders_list. To finish one, use reminders_complete.",
             signature: "reminders_delete({id: string})", kind: .delete, stepSummary: "Deleting a reminder") { input in
            let a = try args(input)
            guard let short = nonEmpty(a["id"]) else { throw ToolError.badInput("id") }
            let id = try await store.fullID(short)
            let old = try await store.info(id: id)
            return .change(ChangeLine(text: "Delete reminder “\(old.title)”", kind: .delete), apply: {
                try await store.delete(id: id)
                return json(["deleted": reminder(old)])
            })
        }
    }

    // MARK: Output

    private static func reminder(_ r: ReminderInfo) -> [String: Any] {
        var out: [String: Any] = ["id": r.id, "title": r.title, "list": r.list, "completed": r.completed]
        if let due = r.due { out["due"] = r.dueHasTime ? CalendarTools.iso(due) : String(CalendarTools.iso(due).prefix(10)) }
        if !r.notes.isEmpty { out["notes"] = r.notes }
        return out
    }

    private static func cardText(_ r: ReminderInfo) -> String {
        r.due.map { "\(r.title) · \(whenText($0, hasTime: r.dueHasTime))" } ?? r.title
    }

    /// "Today 9 AM", "Tomorrow", "Fri Dec 19 3 PM".
    private static func whenText(_ d: Date, hasTime: Bool) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(d) ? "Today" : cal.isDateInTomorrow(d) ? "Tomorrow"
            : d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return hasTime ? "\(day) \(d.formatted(.dateTime.hour().minute()))" : day
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: Input

    private static func args(_ input: String) throws -> [String: Any] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }

    private static func optionalDate(_ a: [String: Any], _ key: String, endOfDay: Bool = false) throws -> Date? {
        guard let s = nonEmpty(a[key]) else { return nil }
        guard let d = CalendarTools.date(s, endOfDay: endOfDay) else {
            throw ToolError.badInput("\(key) must be an ISO 8601 date, like 2026-12-15 or 2026-12-15T09:00")
        }
        return d
    }
}

private extension Optional {
    func orThrow(_ error: Error) throws -> Wrapped {
        guard let self else { throw error }
        return self
    }
}
