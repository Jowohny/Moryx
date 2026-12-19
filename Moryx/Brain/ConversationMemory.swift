import Foundation
import Observation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// The block's budget: about 1,500 tokens at 4 characters a token. The oldest turns drop first.
    static let budgetChars = 6000
    /// Each tool line is cut to this many characters. Results become one `id title start` per item first (sorted-key
    /// JSON put allDay/calendar/end before the id, so a plain prefix kept only the first event's id).
    static let toolLineChars = 240
    static let inputChars = 40
    /// The last tools turn's tools join the next turn's shortlist for this long (follow-ups like "move it to 4").
    static let carryOverSeconds: TimeInterval = 300
    /// "Already done" alone made the 8B answer "Done" to "mark it done" without calling a tool.
    static let header = "Earlier in this conversation (oldest first; it is now %@). These turns are over: don't redo "
        + "them unless asked. To act on something again, call the tools; ids from earlier results still work."
}

/// One finished turn, as the 8B later sees it.
nonisolated struct MemoryTurn: Sendable, Equatable {
    var date: Date
    var request: String
    /// What Moryx said (the final caption).
    var reply: String
    /// `name(args) → result`, one per tool call, each already cut by `ConversationMemory.toolLine`.
    var tools: [String]
    /// Tool families used, for the next turn's shortlist.
    var families: [String]
    /// A confirm card's outcome once tapped: "confirmed", "cancelled" or "some failed".
    var outcome: String?
}

/// The turns of the conversation Moryx is in, each time-stamped, for the next turn's prompt.
/// Lives only in memory: it clears when Moryx closes or turns off.
@MainActor
@Observable
final class ConversationMemory {
    static let shared = ConversationMemory()
    nonisolated static let carryOverSeconds = Tunables.carryOverSeconds

    private(set) var turns: [MemoryTurn] = []
    /// This conversation's id. Tools scope their short ids ("e1") to it, so they last across its turns.
    private(set) var id = UUID()

    func record(_ turn: MemoryTurn) { turns.append(turn) }

    /// Tags the turns waiting on the confirm card (a multi-step request's steps), else the newest turn.
    func setOutcome(_ outcome: String) {
        guard !turns.isEmpty else { return }
        let waiting = turns.indices.filter { turns[$0].outcome == Self.waiting }
        for i in waiting.isEmpty ? [turns.count - 1] : waiting { turns[i].outcome = outcome }
    }

    /// The outcome of a step whose changes wait on the turn's confirm card.
    nonisolated static let waiting = "waiting for the confirm card"

    /// A confirmed change's result (it carries the new item's id, which the pending call didn't have).
    func addResult(change: String, output: String) {
        guard !turns.isEmpty else { return }
        let line = "Confirmed \(change) → \(Self.summary(output))"
        turns[turns.count - 1].tools.append(String(line.prefix(Tunables.toolLineChars)))
    }

    func clear() {
        turns = []
        id = UUID()
    }

    /// The newest turn, if it used tools.
    var lastToolsTurn: MemoryTurn? { turns.last.flatMap { $0.families.isEmpty ? nil : $0 } }

    /// `name(args) → result`, cut to fit. A result with items becomes `id title start` per item.
    nonisolated static func toolLine(_ name: String, input: String, output: String) -> String {
        let input = flat(input)
        let args = input.count > Tunables.inputChars ? input.prefix(Tunables.inputChars) + "…" : Substring(input)
        return String("\(name)(\(args)) → \(summary(output))".prefix(Tunables.toolLineChars))
    }

    /// Every object with an "id" in a JSON result, as `id title start`; the raw text when there is none.
    nonisolated static func summary(_ output: String) -> String {
        guard let data = output.data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data) else { return flat(output) }
        var items: [String] = []
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                if let id = d["id"] as? String {
                    let title = (d["title"] ?? d["name"]) as? String
                    let when = ((d["start"] ?? d["due"] ?? d["firesAt"]) as? String).map { String($0.prefix(16)) }
                    items.append([id, title.map { "\"\($0)\"" }, when].compactMap { $0 }.joined(separator: " "))
                }
                for key in d.keys.sorted() where key != "id" { walk(d[key]!) }
            } else if let a = v as? [Any] { a.forEach(walk) }
        }
        walk(root)
        return items.isEmpty ? flat(output) : items.joined(separator: "; ")
    }

    private nonisolated static func flat(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ") }

    /// The time-stamped block for the system prompt, within budget. "" with no turns.
    func block(now: Date, timeZone: TimeZone) -> String {
        guard !turns.isEmpty else { return "" }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "h:mm a"
        let header = String(format: Tunables.header, clock.string(from: now))
        var room = Tunables.budgetChars - header.count
        var kept: [String] = []
        for (i, turn) in turns.enumerated().reversed() {
            var text = Self.lines(turn, time: clock.string(from: turn.date))
            if i == turns.count - 1, text.count + 1 > room { text = Self.cut(turn, time: clock.string(from: turn.date), room: room - 1) }
            guard text.count + 1 <= room else { break }
            room -= text.count + 1
            kept.append(text)
        }
        return ([header] + kept.reversed()).joined(separator: "\n")
    }

    private static func lines(_ turn: MemoryTurn, time: String) -> String {
        let reply = turn.reply + (turn.outcome.map { " (\($0))" } ?? "")
        return (["[\(time)] User: \(turn.request)"] + turn.tools.map { "[\(time)] Tool: \($0)" } + ["[\(time)] Moryx: \(reply)"])
            .joined(separator: "\n")
    }

    /// The newest turn when it alone is over budget: tool lines go first, then the reply and request are cut.
    private static func cut(_ turn: MemoryTurn, time: String, room: Int) -> String {
        var t = turn
        while !t.tools.isEmpty, lines(t, time: time).count > room { t.tools.removeLast() }
        let over = lines(t, time: time).count - room
        guard over > 0 else { return lines(t, time: time) }
        let replyCut = min(over, max(t.reply.count - 80, 0))
        t.reply = String(t.reply.prefix(t.reply.count - replyCut))
        let rest = lines(t, time: time).count - room
        if rest > 0 { t.request = String(t.request.prefix(max(t.request.count - rest - 1, 0))) + "…" }
        return lines(t, time: time)
    }
}
