import Foundation

/// What a tool does to the user's data. Decides its default permission.
nonisolated enum ToolKind: String, Codable, Sendable { case read, change, delete }

/// How much Moryx may do with a tool without asking. A delete tool can never be `.allow`.
nonisolated enum ToolPermission: String, CaseIterable, Sendable { case off, askFirst, allow }

/// One line on the confirm card, e.g. "Move “Dentist” Tue 3:00 PM → 4:00 PM (this event only)".
nonisolated struct ChangeLine: Codable, Hashable, Sendable {
    var text: String
    var kind: ToolKind
    var icon: ChangeIcon = .other
}

/// What a tool's `prepare` returns: a finished read, or a change that waits for the gate to apply it.
nonisolated enum Prepared: Sendable {
    case result(json: String, card: ResultCard?)
    /// `apply` performs the change and returns a JSON result; `card`, given that result, makes the card shown
    /// once the change has run (a live timer).
    case change(ChangeLine, apply: @Sendable () async throws -> String,
                card: (@Sendable (String) async -> ResultCard?)? = nil)
}

/// Its message goes back to the 8B.
nonisolated enum ToolError: Error {
    case badInput(String)
    case failed(String)
}

nonisolated struct Tool: Sendable {
    var name: String            // a JavaScript identifier
    var family: String          // "Calendar"
    var description: String
    var signature: String       // calendar_list_events({start: string, end: string})
    var kind: ToolKind
    var stepSummary: String
    var prepare: @Sendable (_ inputJSON: String) async throws -> Prepared
}

/// The conversation a call belongs to. `ToolGate` sets it around each call, so a tool can tell conversations
/// apart (the calendar's short event ids are valid only in the conversation that handed them out).
nonisolated enum ToolTurn {
    @TaskLocal static var id: UUID?
}

enum ToolRegistry {
    /// Tools by family name.
    static let families: [String: [Tool]] = ["Calendar": CalendarTools.all(store: CalendarStore()),
                                                   "Weather": WeatherTools.all(),
                                                   "Reminders": RemindersTools.all(store: .shared),
                                                   "Alarms": AlarmsTools.all(store: .shared),
                                                   "Contacts": ContactsTools.all(store: ContactsStore()),
                                                   "Maps": MapsTools.all(),
                                                   "Messages": MessagesTools.all(contacts: ContactsStore())]

    static func enabled(_ p: ToolPermissions) -> [Tool] { enabled(p, among: families.values.flatMap { $0 }) }

    /// Family switched on and tool not `.off`.
    static func enabled(_ p: ToolPermissions, among tools: [Tool]) -> [Tool] {
        tools.filter { p.familyOn($0.family) && p.permission($0) != .off }
    }
}

/// A value handed from a change's `apply` to its `card` maker (they run one after the other, never together).
nonisolated final class Holder<T: Sendable>: @unchecked Sendable {
    var value: T?
}
