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
    /// A planned step: answering in round 1 without calling a tool earns one nudge to call it (a step once said
    /// "I've drafted the text message" and drafted nothing).
    var mustTryTools = false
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
            // …unless the arguments fit exactly one shortlisted tool: then that's the call it meant (a step texting
            // a summary wrote {"to","body"} four rounds running and never drafted the message).
            // A call written as a plain line ("Message_draft({…})"): run it.
            if reply == .answer, let code = bareCall(round.shown, tools: req.tools) {
                reply = .code(code, echo: CodeModePrompt.codeMessage(code))
            }
            if reply == .answer, isBareJSONObject(round.shown) {
                if let code = inferredCall(round.shown, tools: req.tools) {
                    reply = .code(code, echo: CodeModePrompt.codeMessage(code))
                } else {
                    reply = .unreadable("you wrote JSON arguments without calling a tool; call the tool, or answer in plain words")
                }
            } else if case .code(let code, _) = reply, isBareJSONObject(code), let call = inferredCall(code, tools: req.tools) {
                reply = .code(call, echo: CodeModePrompt.codeMessage(call)) // a ```json block run as JavaScript is a syntax error
            }
            if reply == .answer, req.mustTryTools, rounds == 1 {
                reply = .unreadable("you answered without calling a tool, so nothing was done; if this step needs a tool "
                                    + "(a lookup, a draft, a change), call it now, otherwise give your answer again")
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

    /// `return await <tool>(<json>);` when a bare JSON object fits exactly one tool's signature: every key is one of
    /// its arguments and every required (un-?'d) argument is there. Ambiguous or no fit: nil.
    static func inferredCall(_ text: String, tools: [Tool]) -> String? {
        let json = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isBareJSONObject(json), let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        else { return nil }
        let keys = Set(object.keys)
        let fits = tools.filter { tool in
            guard let open = tool.signature.firstIndex(of: "{"), let close = tool.signature.lastIndex(of: "}") else { return false }
            let params = tool.signature[tool.signature.index(after: open)..<close]
            let names = params.matches(of: /(\w+)(\??):/).map { (String($0.1), $0.2.isEmpty) }
            return keys.isSubset(of: Set(names.map(\.0))) && Set(names.filter(\.1).map(\.0)).isSubset(of: keys)
        }
        guard fits.count == 1, let tool = fits.first else { return nil }
        return "return await \(tool.name)(\(json));"
    }

    /// `return await <tool>(…);` for a line that is only a call to a shortlisted tool (any case, `await` optional,
    /// object argument). A call inside a sentence doesn't count.
    static func bareCall(_ text: String, tools: [Tool]) -> String? {
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard let m = l.wholeMatch(of: /(?:await\s+)?([A-Za-z_]\w*)\((\{.*\})\)\s*;?/),
                  let tool = tools.first(where: { $0.name.caseInsensitiveCompare(String(m.1)) == .orderedSame }) else { continue }
            return "return await \(tool.name)(\(m.2));"
        }
        return nil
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
