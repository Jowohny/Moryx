import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let defaultEventMinutes = 60
    /// Events listed to the 8B per call; the rest are counted, not sent.
    static let maxEvents = 50
    static let maxCardEvents = 8
    /// `calendar_find_events` without an end looks this many days past its start.
    static let findDefaultDays = 365
    /// A find whose word matches nothing lists the whole range instead, only up to this long.
    static let maxFallbackSeconds: TimeInterval = 86_400
    static let fallbackHeadline = "No match · all events then"
    /// An event title shorter than this never matches as a whole word inside a find query.
    static let minTitleMatchLength = 4
    /// Told to the 8B when an empty-query find was cut to one day.
    static let emptyQueryCapNote = "With an empty query only one day is listed; use calendar_list_events for longer."
}

/// The Calendar tool family: JSON in, JSON out, a card for lists.
nonisolated enum CalendarTools {
    static var fallbackHeadline: String { Tunables.fallbackHeadline }
    static func all(store: CalendarStore) -> [Tool] {
        [list(store), find(store), create(store), update(store), delete(store)]
    }

    // MARK: Tools

    private static func list(_ store: CalendarStore) -> Tool {
        Tool(name: "calendar_list_events", family: "Calendar",
             description: "List the user's calendar events between two dates. A date alone covers the whole day.",
             signature: "calendar_list_events({start: string, end: string})", kind: .read, stepSummary: "Checking your calendar") { input in
            let a = try args(input)
            let start = try requiredDate(a, "start"), end = try requiredDate(a, "end", endOfDay: true)
            guard end > start else { throw ToolError.badInput("end must be after start") }
            return try await result(store, from: start, to: end, query: nil, day: dayLabel(start, end))
        }
    }

    private static func find(_ store: CalendarStore) -> Tool {
        Tool(name: "calendar_find_events", family: "Calendar",
             description: "Find upcoming calendar events whose title, location or notes contain a word, like a name. Without dates it searches the next year. Not for what is on a day: use calendar_list_events.",
             signature: "calendar_find_events({query: string, start?: string, end?: string})", kind: .read, stepSummary: "Searching your calendar") { input in
            var a = try args(input)
            // An empty query with dates lists everything then: the 8B wrote {query:"", start, end} for "delete
            // everything tomorrow morning" and got "bad input: query" (2026-12-17).
            var query = (a["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty || a["start"] != nil || a["end"] != nil else { throw ToolError.badInput("query") }
            // The 8B also writes the day into the query ("meeting 2026-12-18 15:00"): that day becomes the range.
            if a["start"] == nil, a["end"] == nil,
               let day = query.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
                guard date(String(query[day])) != nil else { throw ToolError.badInput("query has a date I can't read: \(query)") }
                a["start"] = String(query[day]); a["end"] = String(query[day])
                query = query.replacingOccurrences(of: #"\d{4}-\d{2}-\d{2}([T ]\d{1,2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?"#,
                                                   with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            }
            let start = try optionalDate(a, "start") ?? .now
            var end = try optionalDate(a, "end", endOfDay: true)
                ?? Calendar.current.date(byAdding: .day, value: Tunables.findDefaultDays, to: start)!
            guard end > start else { throw ToolError.badInput("end must be after start") }
            // An empty query lists one day at most, not a year of delete candidates (round 4 review).
            var capped = false
            if query.isEmpty, end.timeIntervalSince(start) > Tunables.maxFallbackSeconds {
                end = start.addingTimeInterval(Tunables.maxFallbackSeconds)
                capped = a["end"] != nil
            }
            // With dates, a word no event has ("the meeting tomorrow at 3") falls back to every event in that time:
            // the 8B searched for "meeting" and found nothing to delete (2026-12-17).
            let dated = (a["start"] != nil || a["end"] != nil) && end.timeIntervalSince(start) <= Tunables.maxFallbackSeconds
            return try await result(store, from: start, to: end, query: query.isEmpty ? nil : query, fallback: dated,
                                    day: dayLabel(start, end), extraNote: capped ? Tunables.emptyQueryCapNote : nil)
        }
    }

    private static func create(_ store: CalendarStore) -> Tool {
        Tool(name: "calendar_create_event", family: "Calendar",
             description: "Add an event to the user's calendar. end defaults to \(Tunables.defaultEventMinutes) minutes after start.",
             signature: "calendar_create_event({title: string, start: string, end?: string, location?: string, notes?: string})",
             kind: .change, stepSummary: "Adding to your calendar") { input in
            let a = try args(input)
            guard let title = a["title"] as? String, !title.isEmpty else { throw ToolError.badInput("title") }
            let start = try requiredDate(a, "start")
            let end = try optionalDate(a, "end", endOfDay: true)
                ?? start.addingTimeInterval(Double(Tunables.defaultEventMinutes) * 60)
            guard end > start else { throw ToolError.badInput("end must be after start") }
            let location = a["location"] as? String, notes = a["notes"] as? String
            let line = ChangeLine(text: "Add “\(title)” \(range(start, end, sep: "–"))", kind: .change, icon: .event)
            return .change(line, apply: {
                let made = try await store.create(title: title, start: start, end: end, location: location, notes: notes)
                return json(["created": event(made)])
            })
        }
    }

    private static func update(_ store: CalendarStore) -> Tool {
        Tool(name: "calendar_update_event", family: "Calendar",
             description: "Change one event (this occurrence only, if it repeats). id comes from a list or find result. Moving start keeps the length unless end is given.",
             signature: "calendar_update_event({id: string, title?: string, start?: string, end?: string, location?: string, notes?: string})",
             kind: .change, stepSummary: "Changing your calendar") { input in
            let a = try args(input)
            guard let short = a["id"] as? String, !short.isEmpty else { throw ToolError.badInput("id") }
            let id = try await store.fullID(short) // kept, so Confirm after the turn still finds the event
            let title = a["title"] as? String, location = a["location"] as? String, notes = a["notes"] as? String
            let start = try optionalDate(a, "start"), end = try optionalDate(a, "end", endOfDay: true)
            guard title != nil || location != nil || notes != nil || start != nil || end != nil else {
                throw ToolError.badInput("nothing to change")
            }
            let old = try await store.info(id: id)
            let newStart = start ?? old.start
            let newEnd = end ?? (start.map { old.end.addingTimeInterval($0.timeIntervalSince(old.start)) } ?? old.end)
            guard newEnd > newStart else { throw ToolError.badInput("end must be after start") }
            // A change to what's already there is refused, so the 8B can fix it instead of putting a do-nothing
            // line on the card (it "moved" events to Sunday at their current Friday times, 2026-12-17).
            // A move to the same times is refused even with new notes ("Rescheduled to Sunday", toolmulti p2).
            let timesSame = newStart == old.start && newEnd == old.end
            let moveGoesNowhere = (start != nil || end != nil) && timesSame && (title == nil || title == old.title)
            if moveGoesNowhere {
                throw ToolError.badInput("nothing would change: “\(old.title)” is already at \(range(old.start, old.end, sep: "–")). "
                                         + "To change only notes or location, leave out start and end.")
            }
            guard !timesSame || (title != nil && title != old.title)
                    || (location != nil && location != old.location) || (notes != nil && notes != old.notes) else {
                throw ToolError.badInput("nothing would change: that title, location or notes is already set on “\(old.title)”")
            }
            let text: String
            if start != nil || end != nil {
                text = "Move “\(old.title)” \(range(old.start, old.end, sep: "–")) → \(range(newStart, newEnd, sep: "–")) (this event only)"
            } else {
                var parts: [String] = []
                if let title { parts.append("title “\(old.title)” → “\(title)”") }
                if let location { parts.append("location “\(old.location)” → “\(location)”") }
                if notes != nil { parts.append("notes") }
                text = "Change “\(old.title)” \(parts.joined(separator: ", ")) (this event only)"
            }
            return .change(ChangeLine(text: text, kind: .change, icon: .event), apply: {
                let made = try await store.update(id: id, title: title, start: start, end: end, location: location, notes: notes)
                return json(["updated": event(made)])
            })
        }
    }

    private static func delete(_ store: CalendarStore) -> Tool {
        Tool(name: "calendar_delete_event", family: "Calendar",
             description: "Delete one event (this occurrence only, if it repeats). id comes from a list or find result.",
             signature: "calendar_delete_event({id: string})", kind: .delete, stepSummary: "Deleting from your calendar") { input in
            let a = try args(input)
            guard let short = a["id"] as? String, !short.isEmpty else { throw ToolError.badInput("id") }
            let id = try await store.fullID(short) // kept, so Confirm after the turn still finds the event
            let old = try await store.info(id: id)
            let line = ChangeLine(text: "Delete “\(old.title)” \(format("EEE h:mm a", old.start)) (this event only)", kind: .delete, icon: .delete)
            return .change(line, apply: {
                try await store.delete(id: id)
                return json(["deleted": event(old)])
            })
        }
    }

    // MARK: Results

    private static func result(_ store: CalendarStore, from: Date, to: Date, query: String?, fallback: Bool = false,
                               day: String, extraNote: String? = nil) async throws -> Prepared {
        let all = try await store.infos(from: from, to: to)
        var found = all, notes: [String] = extraNote.map { [$0] } ?? [], fellBack = false
        if let query {
            found = all.filter { [$0.title, $0.location, $0.notes].contains { $0.localizedCaseInsensitiveContains(query) } }
            // Several titles in one query ("Moryx Probe A Moryx Probe B"): each event whose title is in it. The 8B
            // searched that way to move two events, found nothing and created copies instead (2026-12-17).
            // Whole words, 4+ characters, and 2+ titles unless the search is dated: "Art" in "start party" or "Dan"
            // in "abandon" must not become delete candidates for a year (round 4 review).
            if found.isEmpty {
                let named = all.filter { e in
                    guard e.title.count >= Tunables.minTitleMatchLength else { return false }
                    let word = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: e.title) + "(?![\\p{L}\\p{N}])"
                    return query.range(of: word, options: [.regularExpression, .caseInsensitive]) != nil
                }
                if fallback || Set(named.map { $0.title.lowercased() }).count >= 2 { found = named }
            }
            if found.isEmpty && fallback && !all.isEmpty {
                found = all
                fellBack = true
                notes.append("No event mentions “\(query)”; these are all the events in that time.")
            }
        }
        let shown = Array(found.prefix(Tunables.maxEvents))
        var out: [String: Any] = ["events": shown.map(event), "count": found.count]
        if found.count > shown.count { notes.append("Only the first \(shown.count) are listed.") }
        if !notes.isEmpty { out["note"] = notes.joined(separator: " ") }
        let card = CalendarCard(
            dayLabel: day, headline: fellBack ? Tunables.fallbackHeadline : found.isEmpty ? "No events" : found.count == 1 ? "1 event" : "\(found.count) events",
            events: found.prefix(Tunables.maxCardEvents).map {
                CalendarCard.Event(title: $0.title, detail: ([$0.allDay ? "All day" : range($0.start, $0.end, sep: " – ", withDay: false)]
                                                              + ($0.location.isEmpty ? [] : [$0.location])).joined(separator: " · "),
                                   start: $0.start, end: $0.end, allDay: $0.allDay, colorHex: $0.colorHex, location: $0.location)
            })
        return .result(json: json(out), card: ResultCard(content: .calendar(card)))
    }

    private static func event(_ e: EventInfo) -> [String: Any] {
        ["id": e.id, "title": e.title, "start": iso(e.start), "end": iso(e.end), "location": e.location,
         "calendar": e.calendar, "allDay": e.allDay, "recurring": e.recurring]
    }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: Input

    private static func args(_ input: String) throws -> [String: Any] {
        guard let d = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func requiredDate(_ a: [String: Any], _ key: String, endOfDay: Bool = false) throws -> Date {
        guard let d = try optionalDate(a, key, endOfDay: endOfDay) else { throw ToolError.badInput(key) }
        return d
    }

    private static func optionalDate(_ a: [String: Any], _ key: String, endOfDay: Bool = false) throws -> Date? {
        guard let s = a[key] as? String else { return nil }
        guard let d = date(s, endOfDay: endOfDay) else {
            throw ToolError.badInput("\(key) must be an ISO 8601 date, like 2026-12-15T15:00")
        }
        return d
    }

    // MARK: Dates

    private static let patterns = ["yyyy-MM-dd'T'HH:mm:ss.SSSXXX", "yyyy-MM-dd'T'HH:mm:ssXXX", "yyyy-MM-dd'T'HH:mmXXX",
                                   "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm",
                                   "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"]

    /// ISO 8601 with or without an offset (none means local time), or a date alone: the start of that
    /// day, or its last second when `endOfDay`.
    static func date(_ s: String, endOfDay: Bool = false) -> Date? {
        let s = s.trimmingCharacters(in: .whitespaces)
        for p in patterns { if let d = formatter(p).date(from: s) { return d } }
        guard let day = formatter("yyyy-MM-dd").date(from: s) else { return nil }
        guard endOfDay else { return day }
        return Calendar.current.date(byAdding: .day, value: 1, to: day)?.addingTimeInterval(-1)
    }

    /// ISO 8601 with the local offset.
    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f.string(from: d)
    }

    private static func formatter(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = pattern
        return f
    }

    private static func format(_ pattern: String, _ d: Date) -> String { formatter(pattern).string(from: d) }

    /// "Tue Dec 15, 3:00–4:00 PM" (or without the day), "11:30 AM–12:30 PM" across noon.
    private static func range(_ start: Date, _ end: Date, sep: String, withDay: Bool = true) -> String {
        let cal = Calendar.current
        let day = withDay ? format("EEE MMM d, ", start) : ""
        if !cal.isDate(start, inSameDayAs: end) {
            return day + format("h:mm a", start) + sep + format("EEE MMM d, h:mm a", end)
        }
        let samePeriod = format("a", start) == format("a", end)
        return day + format(samePeriod ? "h:mm" : "h:mm a", start) + sep + format("h:mm a", end)
    }

    private static func dayLabel(_ start: Date, _ end: Date) -> String {
        let cal = Calendar.current
        func label(_ d: Date) -> String { cal.isDateInToday(d) ? "Today" : cal.isDateInTomorrow(d) ? "Tomorrow" : format("EEE MMM d", d) }
        return cal.isDate(start, inSameDayAs: end) ? label(start) : "\(label(start)) – \(label(end))"
    }
}
