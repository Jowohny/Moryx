import Foundation
import os

nonisolated struct PendingChange: Sendable {
    var line: ChangeLine
    var apply: @Sendable () async throws -> String
    /// Makes the result card from what `apply` returned (live timer cards), if the tool has one.
    var card: (@Sendable (String) async -> ResultCard?)? = nil
    /// The tool step showing this change, which waits until the confirm card resolves.
    var stepID: UUID? = nil
}

nonisolated enum GateEvent: Sendable {
    case started(id: UUID, tool: Tool)
    /// `pending`: an Ask-first change now waits for the confirm card; it hasn't run.
    case finished(id: UUID, ok: Bool, card: ResultCard?, pending: Bool = false)
}

/// Every tool call from the 8B goes through here. Reads run; Allow changes run up to the cap per turn;
/// Ask-first changes wait as `pending` for the confirm card. Always returns JSON and never throws.
nonisolated final class ToolGate: Sendable {
    private struct State {
        var pending: [PendingChange] = []
        var cards: [ResultCard] = []
        var applied = 0
    }

    private let tools: [String: Tool]
    private let permissions: [String: ToolPermission]
    private let maxChangesPerTurn: Int
    private let events: @Sendable (GateEvent) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Set as `ToolTurn.id` around each call: tools hand out ids valid while it stays the same. Turns pass the
    /// conversation's id (`ConversationMemory.id`), so "e1" from one turn still works in the next.
    private let turn: UUID

    init(tools: [Tool], permissions: [String: ToolPermission], maxChangesPerTurn: Int,
         turn: UUID = UUID(), events: @escaping @Sendable (GateEvent) -> Void) {
        self.turn = turn
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        self.permissions = permissions
        self.maxChangesPerTurn = maxChangesPerTurn
        self.events = events
    }

    var pending: [PendingChange] { state.withLock { $0.pending } }
    var cards: [ResultCard] { state.withLock { $0.cards } }

    func call(_ name: String, inputJSON: String) async -> String {
        await ToolTurn.$id.withValue(turn) { await run(name, inputJSON: inputJSON) }
    }

    private func run(_ name: String, inputJSON: String) async -> String {
        guard let tool = tools[name] else { return Self.errorJSON("tool not available: \(name)") }
        let permission = permissions[name] ?? Self.defaultPermission(tool.kind)
        guard permission != .off else { return Self.errorJSON("tool not available: \(name)") }
        let id = UUID()
        events(.started(id: id, tool: tool))
        func finish(_ ok: Bool, _ json: String, card: ResultCard? = nil, pending: Bool = false) -> String {
            events(.finished(id: id, ok: ok, card: card, pending: pending))
            return json
        }
        // A cancelled call (Moryx closed) leaves no card, pending change or finished step.
        let cancelled = Self.errorJSON("cancelled")
        do {
            let prepared = try await tool.prepare(inputJSON)
            if Task.isCancelled { return cancelled }
            switch prepared {
            case let .result(json, card):
                if let card { state.withLock { $0.cards.append(card) } }
                return finish(true, json, card: card)
            case let .change(line, apply, makeCard):
                // A delete never runs without asking, whatever was saved.
                if permission == .allow && tool.kind != .delete {
                    let allowed = state.withLock { s in
                        guard s.applied < maxChangesPerTurn else { return false }
                        s.applied += 1
                        return true
                    }
                    guard allowed else {
                        return finish(false, Self.errorJSON("limit of \(maxChangesPerTurn) changes without asking reached this turn. Tell the user what is left to do."))
                    }
                    do {
                        let result = try await apply()
                        if Task.isCancelled { return cancelled }
                        let card = await makeCard?(result)
                        if let card { state.withLock { $0.cards.append(card) } }
                        return finish(true, result, card: card)
                    } catch {
                        // A failed apply gives its cap slot back deliberately: nothing changed.
                        state.withLock { $0.applied -= 1 }
                        throw error
                    }
                }
                state.withLock { $0.pending.append(PendingChange(line: line, apply: apply, card: makeCard, stepID: id)) }
                return finish(true, Self.json(["status": "pending", "change": line.text,
                                               "note": "Waiting for the user to confirm."]), pending: true)
            }
        } catch is CancellationError {
            return cancelled
        } catch {
            if Task.isCancelled { return cancelled }
            return finish(false, Self.errorJSON(Self.message(error)))
        }
    }

    private static func defaultPermission(_ kind: ToolKind) -> ToolPermission { kind == .read ? .allow : .askFirst }

    private static func message(_ error: Error) -> String {
        switch error {
        case ToolError.badInput(let m): "bad input: \(m)"
        case ToolError.failed(let m): m
        default: error.localizedDescription
        }
    }

    static func errorJSON(_ message: String) -> String { json(["error": message]) }

    private static func json(_ object: [String: String]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? #"{"error":"unknown"}"#
    }
}
