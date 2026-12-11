import Foundation
import Observation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let basePrompt = "You are Moryx, a voice assistant on the user's iPhone. "
        + "Reply in a few short spoken sentences, no markdown, no lists."
    /// Until tools exist (sub-project 3), so the 8B says it can't instead of making things up.
    static let noToolsLine = "You can't take actions on the phone or look up live or personal information yet "
        + "(no calendar, messages, weather, web). If asked, say so briefly and offer what you can do instead."
    static let notLoadedLine = "My full brain isn't loaded yet, so I can't answer that right now."
    static let errorLine = "Something went wrong — try again."
}

/// What the last turn did, for the debug panel.
nonisolated struct LastTurn: Sendable {
    var request: String
    /// d1's route: answer, tools, think.
    var probabilities: [Double] = []
    var d1Effort: Effort = .low
    var effort: Effort = .low
    var thinkTokens = 0
    var ttftMs = 0.0
    var tokensPerSecond = 0.0
    var reply = ""
    var error: String?
}

/// Runs one turn: d1 picks the effort, the 8B answers into Moryx's caption with its reasoning hidden.
/// Each turn stands alone (no earlier turns in the prompt).
@MainActor
@Observable
final class TurnRunner {
    static let shared = TurnRunner()
    static let notLoadedLine = Tunables.notLoadedLine

    private(set) var isRunning = false
    private(set) var last: LastTurn?
    /// Goes up by one each time a turn finishes (not when it's cancelled).
    private(set) var completedTurns = 0

    @ObservationIgnored private var task: Task<Void, Never>?

    /// Starts a turn unless one is running or the request is blank.
    func submit(_ request: String) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isRunning else { return }
        isRunning = true
        task = Task { await turn(request) }
    }

    /// `submit`, then waits for the turn to end (self-tests).
    func run(_ request: String) async {
        submit(request)
        await task?.value
    }

    /// Moryx closed or turned off: stop the reply and clear it.
    /// Does nothing when no turn is running: cancelling the engine then would abort an 8B load in progress
    /// (leaving the app during the warm-up).
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        System2Engine.shared.cancel()
        HarnessModel.shared.caption = nil
        HarnessModel.shared.state = .listening
        isRunning = false
    }

    private func turn(_ request: String) async {
        let model = HarnessModel.shared
        model.state = .thinking
        var record = LastTurn(request: request)
        do {
            let decision = try await Effort.decision(request)
            record.probabilities = decision.probabilities
            record.d1Effort = decision.effort
            record.effort = Personality.wantsThinking(request) ? .high : Personality.shared.thinking.adjust(decision.effort)
            try Task.checkCancellation()

            if !BrainEngine.shared.system2Ready {
                record.reply = Tunables.notLoadedLine
                model.caption = Caption(speaker: .moryx, text: record.reply)
            } else {
                let engine = System2Engine.shared
                var filter = ThinkFilter()
                for try await chunk in engine.generate(system: systemPrompt(), user: request,
                                                       maxTokens: record.effort.maxTokens,
                                                       thinkBudget: record.effort.thinkBudget) {
                    try Task.checkCancellation()
                    record.reply += filter.feed(chunk)
                    show(record.reply)
                }
                try Task.checkCancellation()
                record.reply += filter.finish()
                show(record.reply)
                if record.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    record.error = "The 8B ended without an answer."
                    model.caption = Caption(speaker: .moryx, text: Tunables.errorLine)
                }
                if let s = engine.lastStats {
                    record.thinkTokens = s.thinkTokens
                    record.ttftMs = s.ttftMs
                    record.tokensPerSecond = s.tokensPerSecond
                }
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return } // `cancel()` cleaned up
            record.error = error.localizedDescription
            model.caption = Caption(speaker: .moryx, text: Tunables.errorLine)
        }
        guard !Task.isCancelled else { return }
        model.state = .listening
        last = record
        completedTurns += 1
        isRunning = false
        task = nil
    }

    /// Shows the reply once it has visible text; the first words switch the sphere to speaking.
    private func show(_ reply: String) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        HarnessModel.shared.state = .speaking
        HarnessModel.shared.caption = Caption(speaker: .moryx, text: text)
    }

    private func systemPrompt() -> String {
        let personality = Personality.shared.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return [Tunables.basePrompt, personality, Tunables.noToolsLine].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
