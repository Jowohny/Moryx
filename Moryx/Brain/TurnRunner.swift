import Foundation
import Observation
import os

// MARK: - Tunables
private nonisolated enum Tunables {
    static let basePrompt = "You are Moryx, a voice assistant on the user's iPhone. "
        + "Reply in a few short spoken sentences, no markdown, no lists."
    /// Turns that aren't tools turns, so the 8B says it can't instead of making things up.
    static let noToolsLine = "In this reply you can't take actions or look up live or personal information. "
        + "If asked for that, say briefly you can't do it yet."
    /// Caption while changes wait on the confirm card. Replaces the 8B's reply, which tends to claim the change
    /// is already done.
    static let pendingLine = "Ready when you are — confirm on the card."
    /// Caption once an email or text draft is on a card. Replaces the 8B's reply, which tends to say it was sent.
    static let draftLine = "Here's the draft — review it and tap Send."
    /// A request with one of these is conditional ("if X, do Y"): before its change reaches the confirm card, the
    /// 8B answers one narrow question, is X true? Inside a tools turn it got negation wrong ("if I don't have…"
    /// found the event and made the change anyway).
    static let conditionalPattern = #"^\s*if\b|\bonly if\b|\bunless\b|,\s*if\b|\bif\b.*\bthen\b"#
    static let conditionSystem = "You check one condition for a voice assistant. Reply with TRUE or FALSE on the "
        + "first line, then one short spoken sentence for the user saying what was found and that nothing was done "
        + "if FALSE."
    /// The plain question, for a condition `Condition` could take apart (negations out, flipped in code).
    /// What was found comes first and the label last: label first, the 8B wrote TRUE and then evidence against it.
    /// FOUND / NOT FOUND, not TRUE / FALSE: it ended "no entry… not supported" with TRUE every time.
    static let factSystem = "You check one statement against what a voice assistant's tools found. \"I\" in the "
        + "statement is the user. First write one short sentence to the user (say \"you\") saying what was found. "
        + "Something with a different name or about a different thing doesn't count. "
        + "Then on the last line write only FOUND if what was found shows the statement, or NOT FOUND if it doesn't."
    /// Added after that sentence when the change is dropped.
    static let notDoneSuffix = "So I didn't do it."
    static let conditionNotMetLine = "That condition isn't met, so I didn't make the change."
    /// Each tool result the check sees is cut to this many characters.
    static let conditionFindingChars = 1500
    /// Captions after the confirm card is tapped (the 8B doesn't run again).
    static let confirmedLine = "Done — all set."
    static let partialLine = "Some of those changes didn't go through."
    static let cancelledLine = "Okay, I won't change anything."
    /// A change's tool step while it waits for the confirm card, and once confirmed.
    static let waitingStep = "Waiting for your OK"
    static let confirmedStep = "Confirmed"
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
    var toolsTurn = false
    /// Why it was or wasn't a tools turn: "d1", "match 0.64", "no tools match"…
    var toolsReason = ""
    /// Shortlisted tools with their scores, "calendar_list_events 0.62".
    var shortlist: [String] = []
    /// Code-mode generations.
    var rounds = 0
    /// Each tool call for conversation memory, `name(args) → result` cut short.
    var toolLines: [String] = []
    /// Tool families the calls used.
    var families: [String] = []
    /// The steps of a multi-step request (`StepPlanner`), each already recorded in conversation memory.
    var steps: [String] = []
    /// Each tool call with its outcome, "calendar_list_events ✓".
    var calls: [String] = []
    /// A conditional request's check: "met", "not met: <why>", or "" when there was none.
    var condition = ""
}

/// What a tools turn hands the main actor, in order.
private nonisolated enum TurnEvent: Sendable {
    case gate(GateEvent)
    case code(CodeModeEvent)
}

/// Runs one turn: d1 picks the effort, the 8B answers into Moryx's caption with its reasoning hidden.
/// Earlier turns of this conversation reach the 8B through `ConversationMemory`'s block in the system prompt.
@MainActor
@Observable
final class TurnRunner {
    static let shared = TurnRunner()
    static let notLoadedLine = Tunables.notLoadedLine
    static let confirmedLine = Tunables.confirmedLine
    static let pendingLine = Tunables.pendingLine
    static let draftLine = Tunables.draftLine
    static let partialLine = Tunables.partialLine
    static let cancelledLine = Tunables.cancelledLine
    static let waitingStep = Tunables.waitingStep
    static let confirmedStep = Tunables.confirmedStep

    private(set) var isRunning = false
    private(set) var last: LastTurn?
    /// Goes up by one each time a turn finishes (not when it's cancelled).
    private(set) var completedTurns = 0

    @ObservationIgnored private var task: Task<Void, Never>?
    /// The running turn; tool events from any other (cancelled) turn are ignored.
    @ObservationIgnored private var turnID: UUID?

    /// Starts a turn unless one is running or the request is blank.
    func submit(_ request: String) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !isRunning else { return }
        isRunning = true
        // The last turn's cards, steps and waiting changes go (its words stay in conversation memory).
        if !PendingChanges.shared.isEmpty { ConversationMemory.shared.setOutcome("not confirmed") }
        PendingChanges.shared.dropAll()
        HarnessModel.shared.cards = []
        HarnessModel.shared.toolSteps = []
        let id = UUID()
        turnID = id
        task = Task { await turn(request, id: id) }
    }

    /// `submit`, then waits for the turn to end (self-tests).
    func run(_ request: String) async {
        submit(request)
        await task?.value
    }

    /// Moryx closed or turned off: stop the reply and any code run, and clear them. A cancelled tool call never
    /// finishes its step, so the steps are cleared rather than left running.
    /// Does nothing when no turn is running: cancelling the engine then would abort an 8B load in progress
    /// (leaving the app during the warm-up).
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        turnID = nil
        System2Engine.shared.cancel()
        HarnessModel.shared.caption = nil
        HarnessModel.shared.toolSteps = []
        HarnessModel.shared.cards = []
        HarnessModel.shared.state = .listening
        isRunning = false
    }

    private func turn(_ request: String, id: UUID) async {
        let model = HarnessModel.shared
        model.state = .thinking
        var record = LastTurn(request: request)
        do {
            let decision = try await Effort.decision(request)
            record.probabilities = decision.probabilities
            record.d1Effort = decision.effort
            record.effort = Personality.wantsThinking(request) ? .high : Personality.shared.thinking.adjust(decision.effort)
            try Task.checkCancellation()

            var shortlist: Shortlist?
            if BrainEngine.shared.system2Ready {
                do {
                    let enabled = ToolRegistry.enabled(ToolPermissions.shared)
                    var found = try await ToolSearch.shared.shortlist(request, among: enabled)
                    // A follow-up ("move it to 1") names no tool: the last tools turn's tools join the shortlist.
                    let carried = Self.carriedTools(last: ConversationMemory.shared.lastToolsTurn, now: .now, enabled: enabled)
                    let listed = Set(found.tools.map(\.name))
                    found.tools += carried.filter { !listed.contains($0.name) }
                    var decision = ToolSearch.isToolsTurn(probabilities: record.probabilities, best: found.best,
                                                          shortlistEmpty: found.tools.isEmpty)
                    let sureAnswer = record.probabilities.count == 3 && record.probabilities[0] >= ToolSearch.confidentAnswer
                    if !decision.yes, !carried.isEmpty, !sureAnswer {
                        decision = (true, "carry-over " + Set(carried.map(\.family)).sorted().joined(separator: ", "))
                    }
                    // A follow-up: d1 saw a bare "Move it to 1." as small talk (low, 64 think tokens), too little to
                    // read the earlier turns and work out what "it" is; the 8B ran out mid-thought or gave up.
                    if decision.yes, !carried.isEmpty { record.effort = max(record.effort, .medium) }
                    (record.toolsTurn, record.toolsReason) = decision
                    record.shortlist = found.tools.map { String(format: "%@ %.2f", $0.name, found.scores[$0.name] ?? 0) }
                    if decision.yes { shortlist = found } else { BrainEvents.note("no tools: \(decision.reason)") }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    record.toolsReason = "tool search failed: \(error.localizedDescription)"
                    BrainEvents.note(record.toolsReason)
                }
                try Task.checkCancellation()
            }

            if !BrainEngine.shared.system2Ready {
                record.reply = Tunables.notLoadedLine
                model.caption = Caption(speaker: .moryx, text: record.reply)
            } else if let shortlist {
                // Parts pointing at different families: the 8B splits the request, and each step runs on its own.
                let steps = StepPlanner.needsPlan(partFamilies: shortlist.partFamilies) ? try await planSteps(request) : [request]
                try Task.checkCancellation()
                if steps.count > 1 {
                    try await stepsTurn(steps, id: id, record: &record)
                } else {
                    try await toolsTurn(request, shortlist: shortlist, id: id, record: &record)
                }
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
        guard !Task.isCancelled, turnID == id else { return }
        model.state = .listening
        last = record
        // What Moryx said is the caption (the pending and draft lines replace the 8B's words). A multi-step
        // request's steps are in memory already.
        if record.steps.isEmpty {
            ConversationMemory.shared.record(MemoryTurn(date: .now, request: request, reply: model.caption?.text ?? record.reply,
                                                        tools: record.toolLines, families: record.families, outcome: nil))
        }
        completedTurns += 1
        isRunning = false
        task = nil
        turnID = nil
    }

    /// Code mode: the 8B writes JavaScript over the shortlisted tools, the gate runs each call, and steps, cards
    /// and the caption follow along. Ask-first changes end up on one confirm card.
    private func toolsTurn(_ request: String, shortlist: Shortlist, id: UUID, record: inout LastTurn) async throws {
        let pending = try await runStep(request, shortlist: shortlist, id: id, maxChanges: ToolPermissions.shared.maxChangesPerTurn,
                                        record: &record)
        addConfirmCard(pending)
    }

    /// A multi-step request: each step gets its own shortlist, code-mode run and condition, and goes into memory
    /// before the next runs (so "the summary from step 1" is there). The change cap is shared; all waiting changes
    /// end up on one confirm card.
    private func stepsTurn(_ steps: [String], id: UUID, record: inout LastTurn) async throws {
        let model = HarnessModel.shared, memory = ConversationMemory.shared
        let enabled = ToolRegistry.enabled(ToolPermissions.shared)
        var pending: [PendingChange] = [], replies: [String] = []
        var changesLeft = ToolPermissions.shared.maxChangesPerTurn
        var earlier: [String] = [] // what earlier steps' tools found and said, for a later step's condition
        record.steps = steps
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            guard turnID == id else { throw CancellationError() }
            BrainEvents.note("step \(i + 1)/\(steps.count): \(step)")
            let found = try await ToolSearch.shared.shortlist(step, among: enabled)
            var stepRecord = LastTurn(request: step)
            stepRecord.effort = record.effort
            var got: [PendingChange] = []
            if found.tools.isEmpty {
                stepRecord.reply = "I couldn't find a tool for that."
            } else {
                got = try await runStep(step, shortlist: found, id: id, maxChanges: max(changesLeft, 0),
                                        earlierFindings: earlier, isStep: true, record: &stepRecord)
            }
            changesLeft -= got.count
            pending += got
            record.calls += stepRecord.calls
            record.toolLines += stepRecord.toolLines
            record.families = Array(Set(record.families + stepRecord.families)).sorted()
            record.rounds += stepRecord.rounds
            record.shortlist += stepRecord.shortlist
            if record.error == nil { record.error = stepRecord.error }
            if !stepRecord.condition.isEmpty { record.condition = stepRecord.condition }
            if record.thinkTokens == 0 { (record.thinkTokens, record.ttftMs, record.tokensPerSecond) =
                (stepRecord.thinkTokens, stepRecord.ttftMs, stepRecord.tokensPerSecond) }
            let said = stepRecord.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !said.isEmpty { replies.append(said) }
            earlier += stepRecord.toolLines + (said.isEmpty ? [] : ["Step \(i + 1) (\(step)) said: \(said)"])
            memory.record(MemoryTurn(date: .now, request: step, reply: said, tools: stepRecord.toolLines,
                                     families: stepRecord.families, outcome: got.isEmpty ? nil : ConversationMemory.waiting))
        }
        record.reply = replies.joined(separator: " ")
        if !pending.isEmpty {
            addConfirmCard(pending)
        } else if model.cards.contains(where: { if case .emailDraft = $0.content { true } else { false } }) {
            model.caption = Caption(speaker: .moryx, text: Tunables.draftLine)
        } else {
            show(record.reply)
        }
    }

    /// Ask-first changes from every step of the turn, on one confirm card.
    private func addConfirmCard(_ pending: [PendingChange]) {
        guard !pending.isEmpty else { return }
        let model = HarnessModel.shared
        model.caption = Caption(speaker: .moryx, text: Tunables.pendingLine)
        model.cards.append(ResultCard(content: .confirm(PendingChanges.shared.add(pending))))
    }

    /// One code-mode run over `shortlist`: steps, cards and the caption follow along, a conditional request's
    /// changes go if its condition isn't met. Returns the changes waiting on the confirm card (not added yet).
    /// `record` gathers calls, rounds and tool lines across steps.
    private func runStep(_ request: String, shortlist: Shortlist, id: UUID, maxChanges: Int,
                         earlierFindings: [String] = [], isStep: Bool = false,
                         record: inout LastTurn) async throws -> [PendingChange] {
        let model = HarnessModel.shared, permissions = ToolPermissions.shared, engine = System2Engine.shared
        let (stream, events) = AsyncStream.makeStream(of: TurnEvent.self)
        defer { events.finish() }
        let gate = ToolGate(tools: shortlist.tools,
                            permissions: Dictionary(shortlist.tools.map { ($0.name, permissions.permission($0)) },
                                                    uniquingKeysWith: { a, _ in a }),
                            maxChangesPerTurn: maxChanges,
                            turn: ConversationMemory.shared.id, events: { events.yield(.gate($0)) })
        // Applies events in order on the main actor, until this turn is cancelled. Returns the calls made.
        let consumer = Task { () -> [String] in
            // Once a change waits on the confirm card, or a draft is on a card, the 8B's words stop reaching the
            // caption (see pendingLine, draftLine).
            var reply = "", names: [UUID: String] = [:], calls: [String] = [], waiting = false
            for await event in stream {
                guard turnID == id else { break }
                switch event {
                case .code(.round): reply = "" // the caption shows only the current round's words
                case .code(.replyDelta(let delta)):
                    reply += delta
                    if !waiting { show(reply) }
                case .gate(.started(let step, let tool)):
                    names[step] = tool.name
                    model.toolSteps.append(ToolStep(id: step, summary: tool.stepSummary, status: .running))
                case .gate(.finished(let step, let ok, let card, let pending)):
                    if let i = model.toolSteps.firstIndex(where: { $0.id == step }) {
                        // A waiting change hasn't run: not done until the confirm card says so.
                        if pending {
                            model.toolSteps[i].summary = Tunables.waitingStep
                            waiting = true
                            model.caption = Caption(speaker: .moryx, text: Tunables.pendingLine)
                        }
                        model.toolSteps[i].status = pending ? .upcoming : ok ? .done : .failed
                    }
                    // The 8B sometimes repeats a call with the same arguments: one card for it, not two.
                    if let card, !model.cards.contains(where: { $0.content == card.content }) {
                        model.cards.append(card)
                        if case .emailDraft = card.content, !waiting {
                            waiting = true
                            model.caption = Caption(speaker: .moryx, text: Tunables.draftLine)
                        }
                    }
                    calls.append("\(names[step] ?? "?") \(pending ? "waiting" : ok ? "✓" : "✗")")
                }
            }
            return calls
        }
        // Round 1's stats (its first token and thinking), taken as round 2 starts.
        let firstStats = OSAllocatedUnfairLock<LlamaStats?>(initialState: nil)
        let findings = OSAllocatedUnfairLock<[String]>(initialState: [])
        let toolLines = OSAllocatedUnfairLock<[String]>(initialState: [])
        let result = try await CodeMode.run(
            CodeModeRequest(request: request, baseSystem: basePrompt(), tools: shortlist.tools, effort: record.effort,
                            now: .now, timeZone: .current, mustTryTools: isStep),
            call: { name, input in
                let output = await gate.call(name, inputJSON: input)
                BrainEvents.note("tool \(name)(\(input.prefix(400))) → \(output.prefix(400))")
                findings.withLock { $0.append("\(name)(\(input)) → \(output.prefix(Tunables.conditionFindingChars))") }
                toolLines.withLock { $0.append(ConversationMemory.toolLine(name, input: input, output: output)) }
                return output
            },
            generate: { messages, maxTokens, thinkBudget in
                let rounds = engine.generate(messages: messages, maxTokens: maxTokens, thinkBudget: thinkBudget)
                // Passes the round through and notes its raw text (code included) for debugging tools.
                return AsyncThrowingStream { continuation in
                    let relay = Task {
                        var text = ""
                        do {
                            for try await chunk in rounds { text += chunk; continuation.yield(chunk) }
                            BrainEvents.note("code mode round: \(text)")
                            continuation.finish()
                        } catch { continuation.finish(throwing: error) }
                    }
                    continuation.onTermination = { _ in relay.cancel() }
                }
            },
            events: { event in
                if case .round(2) = event { firstStats.withLock { $0 = engine.lastStats } }
                events.yield(.code(event))
            })
        events.finish()
        record.calls += await consumer.value
        let lines = toolLines.withLock { $0 }
        record.toolLines += lines
        let used = Set(lines.compactMap { $0.split(separator: "(", maxSplits: 1).first.map(String.init) })
        record.families = Array(Set(record.families + shortlist.tools.filter { used.contains($0.name) }.map(\.family))).sorted()
        try Task.checkCancellation()
        guard turnID == id else { throw CancellationError() }

        record.rounds += result.rounds
        record.reply = result.reply
        if let error = result.error {
            record.error = error
            model.caption = Caption(speaker: .moryx, text: Tunables.errorLine)
        } else if result.reply.isEmpty {
            record.error = "The 8B ended without an answer."
            model.caption = Caption(speaker: .moryx, text: Tunables.errorLine)
        } else if model.cards.contains(where: { if case .emailDraft = $0.content { true } else { false } }) {
            model.caption = Caption(speaker: .moryx, text: Tunables.draftLine)
        } else if gate.pending.isEmpty {
            show(result.reply)
        }
        var pending = gate.pending
        if !pending.isEmpty, Self.isConditional(request) {
            // A step's condition may rest on an earlier step ("if the weather is good" after the forecast step).
            let verdict = try await conditionVerdict(request, findings: earlierFindings + findings.withLock { $0 })
            record.condition = verdict.met ? "met" : "not met: \(verdict.why)"
            BrainEvents.note("condition \(record.condition)")
            if !verdict.met {
                // Dropped like a Cancel (its waiting steps go), then the reason replaces the cancel caption.
                PendingChanges.shared.cancel(PendingChanges.shared.add(pending).id)
                pending = []
                model.caption = Caption(speaker: .moryx, text: verdict.why.isEmpty ? Tunables.conditionNotMetLine : verdict.why)
            }
        }
        if let s = firstStats.withLock({ $0 }) ?? engine.lastStats {
            record.thinkTokens = s.thinkTokens
            record.ttftMs = s.ttftMs
            record.tokensPerSecond = s.tokensPerSecond
        }
        return pending
    }

    /// The enabled tools of the last tools turn's families, while it is under `ConversationMemory.carryOverSeconds` old.
    nonisolated static func carriedTools(last: MemoryTurn?, now: Date, enabled: [Tool]) -> [Tool] {
        guard let last, now.timeIntervalSince(last.date) <= ConversationMemory.carryOverSeconds else { return [] }
        return enabled.filter { last.families.contains($0.family) }
    }

    nonisolated static func isConditional(_ request: String) -> Bool {
        request.range(of: Tunables.conditionalPattern, options: [.regularExpression, .caseInsensitive]) != nil
            || Condition.parse(request) != nil
    }

    /// One narrow question to the 8B: is the request's condition true, given what the tools found? Anything but
    /// a clear FALSE counts as met (the change still waits on the confirm card).
    func conditionVerdict(_ request: String, findings: [String]) async throws -> (met: Bool, why: String) {
        if let condition = Condition.parse(request) {
            let user = "What the tools found:\n\(findings.joined(separator: "\n"))\n\n"
                + "Is this true right now: \"\(condition.positive)\"?"
            let text = try await ask(Tunables.factSystem, user)
            BrainEvents.note("condition \"\(condition.positive)\" flipped \(condition.flipped): \(text.replacingOccurrences(of: "\n", with: " | "))")
            let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let last = lines.last?.uppercased() ?? ""
            let said = lines.dropLast().joined(separator: " ")
            let isFalse = last.contains("NOT FOUND"), isTrue = !isFalse && last.contains("FOUND")
            guard isTrue != isFalse else { return (true, "") } // unclear: the confirm card still asks
            let met = isTrue != condition.flipped
            return (met, met || said.isEmpty ? "" : said + " " + Tunables.notDoneSuffix)
        }
        let user = "The user said: \"\(request)\"\n\nWhat the tools found:\n\(findings.joined(separator: "\n"))\n\n"
            + "Is the user's condition (the if / only if / unless part) true right now?"
        let text = try await ask(Tunables.conditionSystem, user)
        BrainEvents.note("condition check: \(text.replacingOccurrences(of: "\n", with: " | "))")
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", maxSplits: 1)
        let first = lines.first.map { $0.uppercased() } ?? ""
        let why = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (!(first.contains("FALSE") && !first.contains("TRUE")), why)
    }

    /// The request as ordered steps (`StepPlanner`), from one medium-effort 8B answer.
    func planSteps(_ request: String) async throws -> [String] {
        let text = try await ask(StepPlanner.system, request)
        BrainEvents.note("steps: \(text.replacingOccurrences(of: "\n", with: " | "))")
        let steps = StepPlanner.parse(text)
        return steps.isEmpty ? [request] : steps
    }

    /// One medium-effort 8B answer, thinking removed.
    private func ask(_ system: String, _ user: String) async throws -> String {
        var think = ThinkFilter(), text = ""
        for try await chunk in System2Engine.shared.generate(system: system, user: user, maxTokens: Effort.medium.maxTokens,
                                                             thinkBudget: Effort.medium.thinkBudget) {
            text += think.feed(chunk)
        }
        return text + think.finish()
    }

    /// Shows the reply once it has visible text; the first words switch the sphere to speaking.
    private func show(_ reply: String) {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        HarnessModel.shared.state = .speaking
        HarnessModel.shared.caption = Caption(speaker: .moryx, text: text)
    }

    private func systemPrompt() -> String { basePrompt() + "\n\n" + Tunables.noToolsLine }

    /// The base prompt, the user's personality, and the earlier turns of this conversation.
    private func basePrompt() -> String {
        let personality = Personality.shared.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let memory = ConversationMemory.shared.block(now: .now, timeZone: .current)
        return [Tunables.basePrompt, personality, memory].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
