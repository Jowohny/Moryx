@preconcurrency import EventKit
import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let deniedMessage = "I don't have access to your reminders. You can turn it on in Settings › Privacy & Security › Reminders › Moryx."
    static let unknownIDMessage = "No reminder with that id. List the reminders again to get a fresh id."
}

/// One reminder, copied out of EventKit so it can cross actors.
nonisolated struct ReminderInfo: Sendable {
    var id: String          // "r2": a short handle for the reminder's calendarItemIdentifier
    var title: String
    var due: Date?
    /// The due date has a time (not just a day).
    var dueHasTime: Bool
    var list: String
    var notes: String
    var completed: Bool
    /// The long calendarItemIdentifier, for the card (its taps outlive the turn's short ids).
    var fullID: String = ""
}

private nonisolated struct Fetched: @unchecked Sendable { let items: [EKReminder] }

/// EventKit reminders behind an actor. Access is asked for the first time a tool runs.
actor RemindersStore {
    /// The one the tools and the card's checkboxes share.
    static let shared = RemindersStore()

    private let store = EKEventStore()
    /// Short ids handed to the 8B ("r1"), valid only in the conversation that handed them out (`ToolTurn.id`),
    /// like the calendar's: the 8B copies long ids badly.
    private var fullIDs: [String: String] = [:]
    private var shortIDs: [String: String] = [:]
    private var idsTurn: UUID?

    nonisolated static func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToReminders()) ?? false
    }

    nonisolated static var statusText: String {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: "allowed"
        case .notDetermined: "not asked yet"
        default: "denied"
        }
    }

    private func ensureAccess() async throws {
        guard EKEventStore.authorizationStatus(for: .reminder) != .fullAccess else { return }
        guard (try? await store.requestFullAccessToReminders()) == true else { throw ToolError.failed(Tunables.deniedMessage) }
        store.reset() // a store made before the grant must see the data now
    }

    /// Reminder list titles, default first.
    func listNames() async throws -> [String] {
        try await ensureAccess()
        let lists = store.calendars(for: .reminder)
        let def = store.defaultCalendarForNewReminders()
        return lists.sorted { a, _ in a == def }.map(\.title)
    }

    /// Open (or all) reminders, optionally in one list and due before a date, soonest due first.
    func reminders(list: String?, dueBefore: Date?, includeCompleted: Bool) async throws -> [ReminderInfo] {
        try await ensureAccess()
        let lists = try list.map { [try calendar(named: $0)] }
        let predicate = includeCompleted
            ? store.predicateForReminders(in: lists)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: dueBefore, calendars: lists)
        // EventKit calls back off the actor; the reminders are only read back here.
        let found = await withCheckedContinuation { (done: CheckedContinuation<Fetched, Never>) in
            store.fetchReminders(matching: predicate) { done.resume(returning: Fetched(items: $0 ?? [])) }
        }.items
        let distant = Date.distantFuture
        return found
            .filter { r in dueBefore.map { d in (r.dueDateComponents?.date ?? distant) <= d } ?? true }
            .sorted { ($0.dueDateComponents?.date ?? distant) < ($1.dueDateComponents?.date ?? distant) }
            .map(info)
    }

    func info(id: String) async throws -> ReminderInfo { info(try await reminder(id)) }

    func create(title: String, due: Date?, dueHasTime: Bool, list: String?, notes: String?) async throws -> ReminderInfo {
        try await ensureAccess()
        let r = EKReminder(eventStore: store)
        r.title = title
        r.notes = notes
        r.calendar = try list.map { try calendar(named: $0) } ?? store.defaultCalendarForNewReminders()
        if let due {
            let parts: Set<Calendar.Component> = dueHasTime ? [.year, .month, .day, .hour, .minute] : [.year, .month, .day]
            r.dueDateComponents = Calendar.current.dateComponents(parts, from: due)
            if dueHasTime { r.addAlarm(EKAlarm(absoluteDate: due)) } // so it actually alerts at that time
        }
        try store.save(r, commit: true)
        return info(r)
    }

    func complete(id: String) async throws -> ReminderInfo {
        let r = try await reminder(id)
        r.isCompleted = true
        try store.save(r, commit: true)
        return info(r)
    }

    /// Ticks or unticks a reminder by its long id (the card's checkbox).
    func setCompleted(fullID: String, _ done: Bool) async throws -> ReminderInfo {
        try await ensureAccess()
        guard let r = store.calendarItem(withIdentifier: fullID) as? EKReminder else {
            throw ToolError.failed(Tunables.unknownIDMessage)
        }
        r.isCompleted = done
        try store.save(r, commit: true)
        // Not through info(_:): a tap outside the turn mustn't reset the turn's short ids.
        return ReminderInfo(id: fullID, title: r.title ?? "", due: nil, dueHasTime: false, list: r.calendar?.title ?? "",
                            notes: r.notes ?? "", completed: r.isCompleted, fullID: fullID)
    }

    func delete(id: String) async throws {
        try store.remove(try await reminder(id), commit: true)
    }

    /// The long id behind a short one from this turn. A long id passes through, so Confirm after the turn still
    /// reaches the reminder on its card.
    func fullID(_ id: String) throws -> String {
        syncTurn()
        if !id.hasPrefix("r") || Int(id.dropFirst()) == nil { return id }
        guard let full = fullIDs[id] else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return full
    }

    // MARK: Private

    private func reminder(_ id: String) async throws -> EKReminder {
        try await ensureAccess()
        guard let r = store.calendarItem(withIdentifier: try fullID(id)) as? EKReminder else {
            throw ToolError.failed(Tunables.unknownIDMessage)
        }
        return r
    }

    private func calendar(named name: String) throws -> EKCalendar {
        let lists = store.calendars(for: .reminder)
        guard let hit = lists.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame })
                ?? lists.first(where: { $0.title.localizedCaseInsensitiveContains(name) }) else {
            throw ToolError.badInput("no reminder list called \(name). Lists: \(lists.map(\.title).joined(separator: ", "))")
        }
        return hit
    }

    private func syncTurn() {
        guard ToolTurn.id != idsTurn else { return }
        idsTurn = ToolTurn.id
        fullIDs = [:]
        shortIDs = [:]
    }

    private func info(_ r: EKReminder) -> ReminderInfo {
        syncTurn()
        let full = r.calendarItemIdentifier
        let short = shortIDs[full] ?? "r\(shortIDs.count + 1)"
        shortIDs[full] = short
        fullIDs[short] = full
        let comps = r.dueDateComponents
        return ReminderInfo(id: short, title: r.title ?? "", due: comps?.date ?? comps.flatMap { Calendar.current.date(from: $0) },
                            dueHasTime: comps?.hour != nil, list: r.calendar?.title ?? "", notes: r.notes ?? "",
                            completed: r.isCompleted, fullID: full)
    }
}
