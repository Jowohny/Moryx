import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Reasoning tokens the 8B may spend before it must answer, per effort level.
    /// 0 let the 8B reason untagged after the forced </think> when the system prompt has rules (2026-12-10),
    /// so its reasoning leaked into the reply. 64 keeps the reasoning inside the tags.
    static let lowThinkBudget = 64
    static let mediumThinkBudget = 192
    static let highThinkBudget = 768
    /// Tokens for the answer itself, on top of the reasoning budget.
    static let answerTokens = 512
    /// A tool request with more actions than this is high effort.
    static let mediumMaxActions = 3
}

/// How hard the 8B should think before answering. d1 decides it (tools/d1_probe/effort_lab3.py, 2026-12-07:
/// 78% match with hand labels, 1 of 50 off by two levels). Asking d1 for the level directly scored 50–66%.
nonisolated enum Effort: Int, Sendable, Comparable {
    case low, medium, high

    var thinkBudget: Int {
        switch self {
        case .low: Tunables.lowThinkBudget
        case .medium: Tunables.mediumThinkBudget
        case .high: Tunables.highThinkBudget
        }
    }
    var maxTokens: Int { thinkBudget + Tunables.answerTokens }

    static func < (a: Effort, b: Effort) -> Bool { a.rawValue < b.rawValue }

    /// d1's effort plus the route probabilities it came from.
    struct Decision: Sendable {
        let effort: Effort
        /// answer, tools, think.
        let probabilities: [Double]
    }

    static func decide(_ request: String) async throws -> Effort { try await decision(request).effort }

    /// answer → low, think → high, tools → by how many actions the request has. Unsure → one level up.
    static func decision(_ request: String) async throws -> Decision {
        let d1 = D1Engine.shared
        // The router: a 3-way and a 4-way question, averaged (lookup + action fold into tools).
        let a = try await d1.decide(state: request, question: router3).probabilities
        let b = try await d1.decide(state: request, question: router4).probabilities
        let answer: Double = (a[0] + b[0]) / 2, tools: Double = (a[1] + b[1] + b[2]) / 2, think: Double = (a[2] + b[3]) / 2
        let p = [answer, tools, think]
        let move = p.indices.max { p[$0] < p[$1] }!
        let actions = actionCount(request)
        var effort: Effort = switch move {
        case 0: .low
        case 2: .high
        default: actions == 1 ? .low : actions <= Tunables.mediumMaxActions ? .medium : .high
        }
        if p[move] < D1Answer.unsureBelow { effort = Effort(rawValue: min(effort.rawValue + 1, 2))! }
        return Decision(effort: effort, probabilities: p)
    }

    /// Clauses joined by "and", "then", commas and the like.
    static func actionCount(_ request: String) -> Int {
        let parts = request.split(separator: #/,? (?:and then|and|then|after that|also)\b|[,:;]/#)
        return max(1, parts.filter { $0.trimmingCharacters(in: .whitespaces).count > 3 }.count)
    }

    private static let rules = (
        answer: "Reply right away from general knowledge in a sentence or two: greetings, thanks, facts, "
            + "definitions, translations, simple math, jokes, recommendations",
        tools: "Needs current, live or personal information, or an action on the phone: anything about now, today "
            + "or tonight, scores, prices, news, weather, traffic, places, the user's messages, email, calendar, "
            + "reminders, timers, calls, music, apps, settings",
        think: "Needs careful reasoning or a long piece of writing: plans, detailed comparisons, step-by-step "
            + "explanations, word problems, proofs, essays, poems, code"
    )
    private static let question = "What should the assistant do with this request?"
    private static let router3 = D1Question.choice(question, [
        ("answer", rules.answer), ("tools", rules.tools), ("think", rules.think),
    ])
    private static let router4 = D1Question.choice(question, [
        ("answer", rules.answer),
        ("lookup", "Needs current or personal information: anything about now, today or tonight, scores, prices, "
            + "news, weather, traffic, places, the user's messages, email or calendar"),
        ("action", "Do something on the phone: send, call, remind, set a timer, play music, open an app, change a "
            + "setting"),
        ("think", rules.think),
    ])
}
