@preconcurrency import EventKit
import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let deniedMessage = "I don't have access to your calendar. You can turn it on in Settings › Privacy & Security › Calendars › Moryx."
    /// An occurrence is matched to its id by start time, within this many seconds.
    static let occurrenceToleranceSeconds = 1.0
    static let unknownIDMessage = "No event with that id. List the events again to get a fresh id."
}

/// One calendar event, copied out of EventKit so it can cross actors.
nonisolated struct EventInfo: Sendable {
    var id: String          // "e3": a short handle for "<eventIdentifier>|<occurrence start ISO>"
    var title: String
    var start: Date
    var end: Date
    var location: String
    var notes: String
    var calendar: String
    var allDay: Bool
    var recurring: Bool
    /// The calendar's colour (hex RGB), for the card.
    var colorHex: UInt32 = 0xA8C5FF
}

/// EventKit behind an actor. Access is asked for the first time a tool runs.
actor CalendarStore {
    private let store: EKEventStore
    /// Injected for tests; nil asks this store itself.
    private let access: (@Sendable () async -> Bool)?
    /// When set, creates go here (self-test fixtures).
    var testCalendar: EKCalendar?
    /// Short ids handed to the 8B ("e1"), each standing for "<eventIdentifier>|<occurrence start ISO>" (about 90
    /// characters). The 8B copied the long form badly: every update and delete failed with "bad input: id".
    /// They're valid only in the conversation that handed them out (`ToolTurn.id`), so a misremembered id from
    /// an earlier conversation can't hit some other event.
    private var fullIDs: [String: String] = [:]
    private var shortIDs: [String: String] = [:]
    private var idsTurn: UUID?

    init(store: EKEventStore = .init(),
         access: (@Sendable () async -> Bool)? = nil) {
        self.store = store
        self.access = access
    }

    nonisolated static func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    nonisolated static var statusText: String {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: "allowed"
        case .notDetermined: "not asked yet"
        case .writeOnly: "write-only (needs full)"
        default: "denied"
        }
    }

    func setTestCalendar(id: String?) { testCalendar = id.flatMap { store.calendar(withIdentifier: $0) } }

    private func ensureAccess() async throws {
        if let access {
            guard await access() else { throw ToolError.failed(Tunables.deniedMessage) }
        } else if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            guard (try? await store.requestFullAccessToEvents()) == true else { throw ToolError.failed(Tunables.deniedMessage) }
            store.reset() // a store made before the grant must see the data now
        }
    }

    func events(from: Date, to: Date) async throws -> [EKEvent] {
        try await ensureAccess()
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
    }

    func infos(from: Date, to: Date) async throws -> [EventInfo] {
        try await events(from: from, to: to).map(info)
    }

    func info(id: String) async throws -> EventInfo { info(try await occurrence(id)) }

    func create(title: String, start: Date, end: Date, location: String?, notes: String?) async throws -> EventInfo {
        try await ensureAccess()
        guard let calendar = testCalendar ?? store.defaultCalendarForNewEvents else {
            throw ToolError.failed("There is no calendar to add the event to.")
        }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = title
        event.startDate = start
        event.endDate = end
        event.location = location
        event.notes = notes
        try store.save(event, span: .thisEvent)
        return info(event)
    }

    /// Changes this occurrence only. Moving the start keeps the length unless `end` is given.
    func update(id: String, title: String?, start: Date?, end: Date?, location: String?, notes: String?) async throws -> EventInfo {
        let event = try await occurrence(id)
        let oldShort = shortIDs[try fullID(id)]
        let oldStart = event.startDate!, oldEnd = event.endDate!
        if let title { event.title = title }
        if let location { event.location = location }
        if let notes { event.notes = notes }
        if let start { event.startDate = start }
        if let end { event.endDate = end } else if let start { event.endDate = oldEnd.addingTimeInterval(start.timeIntervalSince(oldStart)) }
        guard event.endDate > event.startDate else { throw ToolError.badInput("end must be after start") }
        try store.save(event, span: .thisEvent)
        // A move changes the long id (it carries the start): the event keeps its short id, so "e1" from an earlier
        // turn still reaches it.
        if let oldShort, let old = fullIDs[oldShort] {
            let new = "\(event.eventIdentifier ?? "")|\(CalendarTools.iso(event.startDate))"
            shortIDs[old] = nil
            shortIDs[new] = oldShort
            fullIDs[oldShort] = new
        }
        return info(event)
    }

    func delete(id: String) async throws {
        try store.remove(try await occurrence(id), span: .thisEvent)
    }

    private func occurrence(_ id: String) async throws -> EKEvent {
        try await ensureAccess()
        let parts = try fullID(id).split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let at = CalendarTools.date(parts[1]) else { throw ToolError.badInput("id") }
        let slack = Tunables.occurrenceToleranceSeconds
        let predicate = store.predicateForEvents(withStart: at.addingTimeInterval(-slack), end: at.addingTimeInterval(slack), calendars: nil)
        let hit = store.events(matching: predicate).first {
            $0.eventIdentifier == parts[0] && abs($0.startDate.timeIntervalSince(at)) < slack
        }
        guard let hit else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return hit
    }

    /// The long id behind a short one from this turn. A long id passes through: a change prepared in a turn keeps
    /// it, so Confirm after the turn still reaches the event on its card.
    func fullID(_ id: String) throws -> String {
        syncTurn()
        if id.contains("|") { return id }
        guard let full = fullIDs[id] else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return full
    }

    /// A new turn starts the short ids again.
    private func syncTurn() {
        guard ToolTurn.id != idsTurn else { return }
        idsTurn = ToolTurn.id
        fullIDs = [:]
        shortIDs = [:]
    }

    /// The event with a short id for this turn.
    private func info(_ e: EKEvent) -> EventInfo {
        syncTurn()
        let full = "\(e.eventIdentifier ?? "")|\(CalendarTools.iso(e.startDate))"
        let short = shortIDs[full] ?? "e\(shortIDs.count + 1)"
        shortIDs[full] = short
        fullIDs[short] = full
        return EventInfo(id: short, title: e.title ?? "", start: e.startDate,
                  end: e.endDate, location: e.location ?? "", notes: e.notes ?? "", calendar: e.calendar?.title ?? "",
                  allDay: e.isAllDay, recurring: e.hasRecurrenceRules, colorHex: Self.hex(e.calendar?.cgColor))
    }

    /// A calendar colour as hex RGB (the default glacier when there's none).
    private static func hex(_ color: CGColor?) -> UInt32 {
        guard let c = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
              c.count >= 3 else { return 0xA8C5FF }
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return byte(c[0]) << 16 | byte(c[1]) << 8 | byte(c[2])
    }
}
