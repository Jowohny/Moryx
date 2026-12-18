import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Rounds of code before the 8B is told to answer.
    static let maxRounds = 3
    /// A run's JSON result is cut to this many characters before it goes back to the 8B, so a month of events
    /// can't overflow the 8192-token context.
    static let maxResultChars = 2000
    /// Every round of a tools turn thinks at least this much. Low (64 tokens) cut the 8B off mid-decision: it then
    /// wrote the call's arguments as JSON or prose, or picked the wrong tool.
    static let minEffort: Effort = .medium
}

nonisolated struct CodeModeRequest: Sendable {
    var request: String
    /// Base prompt plus personality.
    var baseSystem: String
    var tools: [Tool]
    var effort: Effort
    var now: Date
    var timeZone: TimeZone
}

nonisolated enum CodeModeEvent: Sendable {
    /// Reply text for the caption: never reasoning, never code.
    case replyDelta(String)
    /// A generation round is starting (1-based).
    case round(Int)
}

nonisolated struct CodeModeResult: Sendable {
    var reply: String
    /// Generations run.
    var rounds: Int
    /// Set when the 8B never stopped writing code, or `generate` failed (e.g. the context overflowed).
    var error: String?
}

/// The 8B writes JavaScript (or its native tool call, turned into JavaScript), the sandbox runs it with the shortlisted tools, the result goes back to the 8B, and
/// after at most `maxRounds` rounds of code it answers. `call` and `generate` are injected by the caller.
nonisolated enum CodeMode {
    /// Throws only CancellationError.
    static func run(_ req: CodeModeRequest,
                    call: @escaping @Sendable (_ tool: String, _ inputJSON: String) async -> String,
                    generate: @escaping @Sendable ([ChatMessage], _ maxTokens: Int, _ thinkBudget: Int?) -> AsyncThrowingStream<String, Error>,
                    events: @escaping @Sendable (CodeModeEvent) -> Void) async throws -> CodeModeResult {
        var messages = [
            ChatMessage(role: .system, content: CodeModePrompt.system(base: req.baseSystem, tools: req.tools,
                                                                      now: req.now, timeZone: req.timeZone)),
            ChatMessage(role: .user, content: req.request),
        ]
        var rounds = 0
        while true {
            try Task.checkCancellation()
            rounds += 1
            events(.round(rounds))
            let round: (text: String, shown: String)
            do {
                let effort = rounds == 1 ? max(req.effort, Tunables.minEffort) : Tunables.minEffort
                round = try await generateRound(messages, effort: effort,
                                                maxTokens: max(req.effort, Tunables.minEffort).maxTokens,
                                                generate: generate, events: events)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return CodeModeResult(reply: "", rounds: rounds, error: "generate failed: \(error)")
            }
            var reply = CodeBlock.read(round.text)
            // The 8B sometimes writes a tool's arguments as bare JSON instead of calling it (after its thinking
            // budget runs out): that's no answer, so it hears why and calls again.
            if reply == .answer, isBareJSONObject(round.shown) {
                reply = .unreadable("you wrote JSON arguments without calling a tool; call the tool, or answer in plain words")
            }
            if reply == .answer {
                return CodeModeResult(reply: round.shown.trimmingCharacters(in: .whitespacesAndNewlines), rounds: rounds)
            }
            if rounds > Tunables.maxRounds {
                return CodeModeResult(reply: round.shown.trimmingCharacters(in: .whitespacesAndNewlines), rounds: rounds,
                                      error: "still writing code after \(Tunables.maxRounds) rounds")
            }
            let json: String
            switch reply {
            case .code(let code, let echo):
                json = try await Sandbox.run(code, tools: req.tools, call: call)
                messages.append(ChatMessage(role: .assistant, content: echo))
            case .unreadable(let reason):
                // Never the answer: the 8B sees why and can call again.
                json = CodeModePrompt.unreadableCall(reason)
                messages.append(ChatMessage(role: .assistant, content: round.text))
            case .answer, .garbled:
                // A fence or marker with nothing usable: the caption guard already cut the round there, so it isn't
                // a whole answer either.
                messages.append(ChatMessage(role: .assistant, content: round.text))
                messages.append(ChatMessage(role: .user, content: CodeModePrompt.answerNow))
                continue
            }
            messages.append(ChatMessage(role: .user, content: CodeModePrompt.result(json, maxChars: Tunables.maxResultChars)))
            if rounds == Tunables.maxRounds {
                messages.append(ChatMessage(role: .user, content: CodeModePrompt.answerNow))
            }
        }
    }

    private static func isBareJSONObject(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), t.hasSuffix("}") else { return false }
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8))) is [String: Any]
    }

    /// One generation: the visible text (reasoning removed) and what the caption guard let through.
    private static func generateRound(_ messages: [ChatMessage], effort: Effort, maxTokens: Int,
                                      generate: @Sendable ([ChatMessage], Int, Int?) -> AsyncThrowingStream<String, Error>,
                                      events: @Sendable (CodeModeEvent) -> Void) async throws -> (text: String, shown: String) {
        var think = ThinkFilter(), caption = CodeBlock.CaptionGuard()
        var text = "", shown = ""
        func show(_ visible: String) {
            text += visible
            let delta = caption.feed(visible)
            if !delta.isEmpty { shown += delta; events(.replyDelta(delta)) }
        }
        for try await chunk in generate(messages, maxTokens, effort.thinkBudget) { show(think.feed(chunk)) }
        try Task.checkCancellation()
        show(think.finish())
        let rest = caption.finish()
        if !rest.isEmpty { shown += rest; events(.replyDelta(rest)) }
        return (text, shown)
    }
}
