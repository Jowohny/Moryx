import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Longest timer the 8B may start.
    static let maxTimerHours = 24.0
    static let defaultTimerLabel = "Timer"
    static let defaultAlarmLabel = "Alarm"
}

/// The Alarms family: timers and alarms that ring like the Clock app's (AlarmKit).
nonisolated enum AlarmsTools {
    static func all(store: AlarmsStore) -> [Tool] {
        [timer(store), alarm(store), list(store), cancel(store)]
    }

    private static func timer(_ store: AlarmsStore) -> Tool {
        Tool(name: "timer_start", family: "Alarms",
             description: "Start a countdown timer that rings when it ends. Give hours, minutes and/or seconds.",
             signature: "timer_start({hours?: number, minutes?: number, seconds?: number, label?: string})", kind: .change,
             stepSummary: "Starting a timer") { input in
            let a = try args(input)
            let seconds = number(a["hours"]) * 3600 + number(a["minutes"]) * 60 + number(a["seconds"])
            guard seconds >= 1 else { throw ToolError.badInput("give a duration: hours, minutes or seconds") }
            guard seconds <= Tunables.maxTimerHours * 3600 else { throw ToolError.badInput("timers can be at most 24 hours") }
            let label = text(a["label"]) ?? Tunables.defaultTimerLabel
            let line = ChangeLine(text: "Start a \(durationText(seconds)) timer “\(label)”", kind: .change, icon: .timer)
            let started = Holder<AlarmInfo>()
            return .change(line, apply: {
                let info = try await store.startTimer(seconds: seconds, label: label)
                started.value = info
                return json(["started": alarm(info)])
            }, card: { _ in started.value.map { ResultCard(content: .timer(timerCard($0, total: seconds))) } })
        }
    }

    private static func alarm(_ store: AlarmsStore) -> Tool {
        Tool(name: "alarm_set", family: "Alarms",
             description: "Set an alarm. time is HH:mm (the next time it comes round) or an ISO date and time. "
                + "repeats makes it weekly: weekdays (monday…sunday), \"weekdays\", \"weekends\" or \"daily\".",
             signature: "alarm_set({time: string, label?: string, repeats?: string[]})", kind: .change,
             stepSummary: "Setting an alarm") { input in
            let a = try args(input)
            guard let timeText = text(a["time"]) else { throw ToolError.badInput("time") }
            let weekdays = try repeatDays(a["repeats"])
            let date = try alarmDate(timeText)
            let label = text(a["label"]) ?? Tunables.defaultAlarmLabel
            let when = weekdays.isEmpty ? dayTimeText(date)
                : "\(date.formatted(.dateTime.hour().minute())) every \(weekdays.map(shortName).joined(separator: ", "))"
            let line = ChangeLine(text: "Alarm “\(label)” \(when)", kind: .change, icon: .alarm)
            let set = Holder<AlarmInfo>()
            return .change(line, apply: {
                let info = try await store.setAlarm(at: date, weekdays: weekdays, label: label)
                set.value = info
                return json(["set": alarm(info)])
            }, card: { _ in set.value.map { ResultCard(content: .timer(timerCard($0, total: 0, fallbackDate: date))) } })
        }
    }

    private static func list(_ store: AlarmsStore) -> Tool {
        Tool(name: "alarms_list", family: "Alarms",
             description: "List the timers and alarms Moryx has set, soonest first.",
             signature: "alarms_list({})", kind: .read, stepSummary: "Checking your alarms") { _ in
            let all = try await store.all()
            let next = all.first { ($0.firesAt ?? .distantPast) > .now }
            return .result(json: json(["alarms": all.map(alarm), "count": all.count]),
                           card: next.map { ResultCard(content: .timer(timerCard($0, total: 0))) })
        }
    }

    private static func cancel(_ store: AlarmsStore) -> Tool {
        Tool(name: "alarm_cancel", family: "Alarms",
             description: "Cancel one timer or alarm. id comes from alarms_list.",
             signature: "alarm_cancel({id: string})", kind: .delete, stepSummary: "Cancelling an alarm") { input in
            let a = try args(input)
            guard let short = text(a["id"]) else { throw ToolError.badInput("id") }
            let id = try await store.fullIDString(short) // kept, so Confirm after the turn still finds it
            let old = try await store.info(id: id)
            let what = old.isTimer ? "timer" : "alarm"
            return .change(ChangeLine(text: "Cancel \(what) “\(old.label)”", kind: .delete, icon: .delete), apply: {
                try await store.cancel(id: id)
                return json(["cancelled": alarm(old)])
            })
        }
    }

    // MARK: Output

    /// The live card for a timer or alarm. A timer's `total` is its length (0 when unknown: the time left is used).
    static func timerCard(_ a: AlarmInfo, total: TimeInterval, fallbackDate: Date? = nil) -> TimerCard {
        let fire = a.firesAt ?? fallbackDate ?? .now
        return TimerCard(kind: a.isTimer ? .timer : .alarm, label: a.label, total: total > 0 ? total : max(fire.timeIntervalSinceNow, 1),
                         fireDate: fire, alarmID: a.fullID, paused: a.state == "paused", remainingWhenPaused: nil)
    }

    private static func alarm(_ a: AlarmInfo) -> [String: Any] {
        var out: [String: Any] = ["id": a.id, "label": a.label, "kind": a.isTimer ? "timer" : "alarm", "state": a.state]
        if let firesAt = a.firesAt { out["fires_at"] = CalendarTools.iso(firesAt) }
        if let time = a.time { out["time"] = time }
        if !a.weekdays.isEmpty { out["repeats"] = a.weekdays.map(\.rawValue) }
        return out
    }

    /// "10 min", "1 hr 30 min", "45 sec".
    private static func durationText(_ s: TimeInterval) -> String {
        let h = Int(s) / 3600, m = Int(s) % 3600 / 60, sec = Int(s) % 60
        return [h > 0 ? "\(h) hr" : nil, m > 0 ? "\(m) min" : nil, sec > 0 ? "\(sec) sec" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }

    private static func dayTimeText(_ d: Date) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(d) ? "today" : cal.isDateInTomorrow(d) ? "tomorrow"
            : d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(day) \(d.formatted(.dateTime.hour().minute()))"
    }

    private static func shortName(_ w: Locale.Weekday) -> String { w.rawValue.capitalized }

    private static func json(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // MARK: Input

    /// HH:mm → the next time it comes round; otherwise an ISO date and time in the future.
    private static func alarmDate(_ s: String) throws -> Date {
        let parts = s.split(separator: ":")
        if parts.count == 2, s.count <= 5, let h = Int(parts[0]), let m = Int(parts[1]) {
            guard (0..<24).contains(h), (0..<60).contains(m) else { throw ToolError.badInput("time \(s) isn't a time of day") }
            return Calendar.current.nextDate(after: .now, matching: DateComponents(hour: h, minute: m, second: 0),
                                             matchingPolicy: .nextTime)!
        }
        guard let d = CalendarTools.date(s) else { throw ToolError.badInput("time must be HH:mm or an ISO date and time, not \(s)") }
        guard d > .now else { throw ToolError.badInput("that time has passed") }
        return d
    }

    /// Days in week order with their English names (`Locale.Weekday` raw values are "mon", "tue"…).
    private static let week: [(Locale.Weekday, String)] = [(.monday, "monday"), (.tuesday, "tuesday"),
        (.wednesday, "wednesday"), (.thursday, "thursday"), (.friday, "friday"), (.saturday, "saturday"), (.sunday, "sunday")]

    /// repeats as the 8B writes it: a list or one string; day names (3+ letters), "weekdays", "weekends",
    /// "daily"/"every day", or a range like "mon-fri". A day it can't read is refused: a silent one-off alarm
    /// is worse than an error (the 8B wrote ["weekdays"], got "not a weekday", and retried without repeats).
    private static func repeatDays(_ value: Any?) throws -> [Locale.Weekday] {
        let parts: [String] = switch value {
        case let list as [String]: list
        case let text as String: [text]
        case nil: []
        default: throw ToolError.badInput("repeats must be a list of weekdays")
        }
        var days = Set<Int>()
        for part in parts {
            let tokens = part.lowercased().replacingOccurrences(of: " and ", with: ",")
                .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "/" })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            for token in tokens { days.formUnion(try dayIndexes(token)) }
        }
        return days.sorted().map { week[$0].0 }
    }

    private static func dayIndexes(_ token: String) throws -> Set<Int> {
        switch token.replacingOccurrences(of: "every ", with: "") {
        case "weekday", "weekdays", "work days", "workdays": return [0, 1, 2, 3, 4]
        case "weekend", "weekends": return [5, 6]
        case "day", "daily", "everyday", "all": return Set(0..<7)
        default: break
        }
        let ends = token.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        if ends.count == 2, let from = dayIndex(ends[0]), let to = dayIndex(ends[1]) {
            return Set(from <= to ? Array(from...to) : Array(from...6) + Array(0...to))
        }
        guard let one = dayIndex(token) else { throw ToolError.badInput("repeats has \(token), not a weekday") }
        return [one]
    }

    /// "mon", "Monday", "mondays" → 0.
    private static func dayIndex(_ s: String) -> Int? {
        let key = s.hasSuffix("s") && s.count > 3 ? String(s.dropLast()) : s
        guard key.count >= 3 else { return nil }
        return week.firstIndex { $0.1.hasPrefix(key) }
    }

    private static func args(_ input: String) throws -> [String: Any] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        guard let d = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            throw ToolError.badInput("expected a JSON object")
        }
        return d
    }

    private static func number(_ v: Any?) -> Double {
        if let n = v as? Double { return n }
        if let n = v as? Int { return Double(n) }
        if let s = v as? String, let n = Double(s) { return n }
        return 0
    }

    private static func text(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
}
