import AlarmKit
import Foundation
import SwiftUI

// MARK: - Tunables
private nonisolated enum Tunables {
    static let deniedMessage = "I don't have permission to set alarms. You can turn it on in Settings › Moryx › Alarms & Timers."
    static let unknownIDMessage = "No alarm or timer with that id. List them again to get a fresh id."
    static let tint = Color(red: 0.55, green: 0.78, blue: 0.95)
    /// Where labels are kept: AlarmKit doesn't hand them back.
    static let labelsKey = "alarms.labels"
}

/// Moryx's alarms carry no extra data; the label lives in the alert title.
nonisolated struct MoryxAlarmMetadata: AlarmMetadata {}

/// One alarm or timer Moryx set, copied out of AlarmKit.
nonisolated struct AlarmInfo: Sendable {
    var id: String              // "a2": a short handle for the AlarmKit UUID
    var label: String
    var isTimer: Bool
    /// When it goes off next (timers and one-off alarms).
    var firesAt: Date?
    /// "07:30" for alarms set by time of day.
    var time: String?
    var weekdays: [Locale.Weekday]
    var state: String           // scheduled, countdown, paused, alerting
}

/// AlarmKit behind an actor: timers and alarms that ring like the Clock app's, even in silent mode.
actor AlarmsStore {
    /// AlarmKit's manager isn't Sendable; it's only used from this actor.
    nonisolated(unsafe) private let manager = AlarmManager.shared
    /// Short ids per tool turn, like the calendar's.
    private var fullIDs: [String: UUID] = [:]
    private var shortIDs: [UUID: String] = [:]
    private var idsTurn: UUID?

    nonisolated static func requestAccess() async -> Bool {
        (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    }

    nonisolated static var statusText: String {
        switch AlarmManager.shared.authorizationState {
        case .authorized: "allowed"
        case .notDetermined: "not asked yet"
        default: "denied"
        }
    }

    private func ensureAccess() async throws {
        if manager.authorizationState == .authorized { return }
        guard (try? await manager.requestAuthorization()) == .authorized else { throw ToolError.failed(Tunables.deniedMessage) }
    }

    func all() async throws -> [AlarmInfo] {
        try await ensureAccess()
        return try manager.alarms.map(info).sorted { ($0.firesAt ?? .distantFuture) < ($1.firesAt ?? .distantFuture) }
    }

    func info(id: String) async throws -> AlarmInfo {
        try await ensureAccess()
        let uuid = try fullID(id)
        guard let alarm = try manager.alarms.first(where: { $0.id == uuid }) else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return info(alarm)
    }

    func startTimer(seconds: TimeInterval, label: String) async throws -> AlarmInfo {
        try await ensureAccess()
        let id = UUID()
        saveLabel(label, for: id)
        let alarm = try await manager.schedule(id: id, configuration: .timer(duration: seconds, attributes: attributes(label)))
        return info(alarm)
    }

    /// A one-off alarm at `date`, or (with `weekdays`) a weekly one at that time of day.
    func setAlarm(at date: Date, weekdays: [Locale.Weekday], label: String) async throws -> AlarmInfo {
        try await ensureAccess()
        let id = UUID()
        saveLabel(label, for: id)
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let schedule: Alarm.Schedule = weekdays.isEmpty
            ? .fixed(date)
            : .relative(.init(time: .init(hour: parts.hour ?? 0, minute: parts.minute ?? 0), repeats: .weekly(weekdays)))
        let alarm = try await manager.schedule(id: id, configuration: .alarm(schedule: schedule, attributes: attributes(label)))
        return info(alarm)
    }

    func cancel(id: String) async throws {
        try await ensureAccess()
        let uuid = try fullID(id)
        try manager.cancel(id: uuid)
        saveLabel(nil, for: uuid)
    }

    /// The AlarmKit id behind a short one from this turn; a UUID string passes through (Confirm after the turn).
    func fullIDString(_ id: String) throws -> String { try fullID(id).uuidString }

    // MARK: Private

    private func fullID(_ id: String) throws -> UUID {
        syncTurn()
        if let uuid = UUID(uuidString: id) { return uuid }
        guard let uuid = fullIDs[id] else { throw ToolError.failed(Tunables.unknownIDMessage) }
        return uuid
    }

    private func attributes(_ label: String) -> AlarmAttributes<MoryxAlarmMetadata> {
        AlarmAttributes(presentation: AlarmPresentation(alert: .init(title: LocalizedStringResource(stringLiteral: label))),
                               tintColor: Tunables.tint)
    }

    private func syncTurn() {
        guard ToolTurn.id != idsTurn else { return }
        idsTurn = ToolTurn.id
        fullIDs = [:]
        shortIDs = [:]
    }

    private func info(_ a: Alarm) -> AlarmInfo {
        syncTurn()
        let short = shortIDs[a.id] ?? "a\(shortIDs.count + 1)"
        shortIDs[a.id] = short
        fullIDs[short] = a.id
        var firesAt: Date?, time: String?, weekdays: [Locale.Weekday] = []
        switch a.schedule {
        case .fixed(let date)?: firesAt = date
        case .relative(let r)?:
            time = String(format: "%02d:%02d", r.time.hour, r.time.minute)
            if case .weekly(let days) = r.repeats { weekdays = days }
        default: break
        }
        let isTimer = a.schedule == nil && a.countdownDuration != nil
        if isTimer, firesAt == nil, let total = a.countdownDuration?.preAlert {
            firesAt = (timerStarts[a.id] ?? .now).addingTimeInterval(total)
        }
        let state: String = switch a.state {
        case .scheduled: "scheduled"
        case .countdown: "countdown"
        case .paused: "paused"
        case .alerting: "alerting"
        @unknown default: "unknown"
        }
        return AlarmInfo(id: short, label: labels[a.id.uuidString] ?? "", isTimer: isTimer, firesAt: firesAt, time: time,
                         weekdays: weekdays, state: state)
    }

    // Labels and timer start times, kept across launches.
    private var labels: [String: String] {
        UserDefaults.standard.dictionary(forKey: Tunables.labelsKey) as? [String: String] ?? [:]
    }
    private func saveLabel(_ label: String?, for id: UUID) {
        var all = labels
        all[id.uuidString] = label
        UserDefaults.standard.set(all, forKey: Tunables.labelsKey)
        var starts = UserDefaults.standard.dictionary(forKey: Tunables.labelsKey + ".starts") as? [String: Date] ?? [:]
        starts[id.uuidString] = label == nil ? nil : Date.now
        UserDefaults.standard.set(starts, forKey: Tunables.labelsKey + ".starts")
    }
    private var timerStarts: [UUID: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: Tunables.labelsKey + ".starts") as? [String: Date] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }
}
