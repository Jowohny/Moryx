import Foundation

/// A result Moryx shows under the tool steps once a tool returns. Plain data (Codable) so the
/// agent can fill it later; the views only render it.
struct ResultCard: Identifiable, Codable, Hashable, Sendable {
    enum Content: Codable, Hashable, Sendable {
        case calendar(CalendarCard)
        case emailDraft(EmailDraftCard)
        case weather(WeatherCard)
        /// Kept so old cards decode; no tool builds it any more.
        case list(ListCard)
        case confirm(ConfirmCard)
        case travel(TravelCard)
        case places(PlacesCard)
        case contacts(ContactsCard)
        case reminders(RemindersCard)
        case timer(TimerCard)
    }

    var id = UUID()
    var content: Content
}

struct CalendarCard: Codable, Hashable, Sendable {
    struct Event: Codable, Hashable, Sendable {
        var title: String          // "Design review"
        var detail: String         // "2:00 – 2:45 PM · Room B"
        var start = Date.distantPast
        var end = Date.distantPast
        var allDay = false
        /// The event's calendar colour (hex RGB).
        var colorHex: UInt32 = 0xA8C5FF
        var location = ""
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
    var scene: WeatherScene = .cloudy
    var isDaylight = true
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
        var icon: ChangeIcon = .other
    }
    var id: UUID
    var lines: [Line]
    /// Confirmed or cancelled: the buttons hide.
    var resolved: Bool
}

// MARK: - Soft cards

/// What a place is, for the little building drawn for it.
nonisolated enum PlaceKind: String, Codable, Hashable, Sendable { case home, building, cafe, airport, park }
nonisolated enum TravelMode: String, Codable, Hashable, Sendable { case driving, walking, transit, cycling }
/// The weather card's scene.
nonisolated enum WeatherScene: String, Codable, Hashable, Sendable {
    case clear, partlyCloudy, cloudy, rain, snow, storm, fog, wind
}
/// The icon on a confirm card line: what the change touches.
nonisolated enum ChangeIcon: String, Codable, Hashable, Sendable { case event, reminder, timer, alarm, contact, delete, other }

/// How long to get somewhere: a road between two places with a car on it.
nonisolated struct TravelCard: Codable, Hashable, Sendable {
    struct End: Codable, Hashable, Sendable {
        var name: String           // "Home"
        var address: String        // "1180 Lincoln Ave"
        var kind: PlaceKind
    }
    var from: End
    var to: End
    var mode: TravelMode
    var minutes: Int
    var duration: String           // "24 min"
    var distance: String           // "12.4 mi"
    var arrival: String            // "3:42 PM"
    var via: String?
}

/// Places near somewhere, as pins on a little drawn map.
nonisolated struct PlacesCard: Codable, Hashable, Sendable {
    struct Place: Codable, Hashable, Sendable {
        var name: String
        var address: String
        var distance: String       // "0.3 mi"
        var phone: String?
        var kind: PlaceKind
        /// Direction from the search centre, in radians clockwise from north.
        var bearing: Double
        var meters: Double
    }
    var query: String              // "coffee"
    var near: String               // "you"
    var places: [Place]
}

nonisolated struct ContactsCard: Codable, Hashable, Sendable {
    struct Labeled: Codable, Hashable, Sendable { var label: String; var value: String }
    struct Person: Codable, Hashable, Sendable {
        var name: String
        var company: String
        var phones: [Labeled]
        var emails: [Labeled]
        var birthdayMonth: Int?
        var birthdayDay: Int?
        /// The contact's small photo, when they have one.
        var thumbnail: Data?
    }
    var people: [Person]
}

nonisolated struct RemindersCard: Codable, Hashable, Sendable {
    struct Item: Codable, Hashable, Sendable {
        /// The reminder's full calendarItemIdentifier (taps write to it after the turn's short ids are gone).
        var id: String
        var title: String
        var due: Date?
        var dueHasTime: Bool
        var done: Bool
    }
    var list: String
    var items: [Item]
}

/// A live timer or alarm.
nonisolated struct TimerCard: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case timer, alarm }
    var kind: Kind
    var label: String
    var total: TimeInterval
    var fireDate: Date
    /// The AlarmKit alarm's full UUID string.
    var alarmID: String
    var paused: Bool
    var remainingWhenPaused: TimeInterval?
}
