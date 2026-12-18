import Foundation

/// A result Moryx shows under the tool steps once a tool returns. Plain data (Codable) so the
/// agent can fill it later; the views only render it.
struct ResultCard: Identifiable, Codable, Hashable, Sendable {
    enum Content: Codable, Hashable, Sendable {
        case calendar(CalendarCard)
        case emailDraft(EmailDraftCard)
        case weather(WeatherCard)
        case list(ListCard)
        case confirm(ConfirmCard)
    }

    var id = UUID()
    var content: Content
}

struct CalendarCard: Codable, Hashable, Sendable {
    struct Event: Codable, Hashable, Sendable {
        var title: String          // "Design review"
        var detail: String         // "2:00 – 2:45 PM · Room B"
    }
    var dayLabel: String           // "Today"
    var headline: String           // "2 events left"
    var events: [Event]
}

struct EmailDraftCard: Codable, Hashable, Sendable {
    enum Channel: String, Codable, Hashable, Sendable { case email, message }
    var subject: String            // "Running late" (empty for a text)
    var recipient: String          // "Sam Lee"
    var body: String
    var channel: Channel = .email
    /// Emails or phone numbers the compose sheet is filled with.
    var addresses: [String] = []
}

struct WeatherCard: Codable, Hashable, Sendable {
    struct Hour: Codable, Hashable, Sendable {
        var time: String           // "3 PM"
        var temperature: Int
    }
    var location: String           // "San Jose"
    var temperature: Int
    var condition: String          // "Partly cloudy"
    var high: Int
    var low: Int
    var hourly: [Hour]
}

struct ListCard: Codable, Hashable, Sendable {
    struct Item: Identifiable, Codable, Hashable, Sendable {
        var id = UUID()
        var text: String
        var done = false
    }
    var title: String              // "Groceries"
    var items: [Item]
}

/// Changes waiting for the user's tap (Confirm all / Cancel). Nothing runs until Confirm all.
nonisolated struct ConfirmCard: Codable, Hashable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        enum Status: String, Codable, Hashable, Sendable { case waiting, done, failed }
        var text: String           // "Add “Lunch with Sam” Tue 12:00–1:00 PM"
        var kind: ToolKind
        var status: Status
    }
    var id: UUID
    var lines: [Line]
    /// Confirmed or cancelled: the buttons hide.
    var resolved: Bool
}
