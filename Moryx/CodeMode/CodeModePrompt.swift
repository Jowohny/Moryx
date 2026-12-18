qhimport Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let clockIntro = "Now it is"
    static let toolsIntro = "You can call these functions:"
    static let rules = """
        How to reply:
        - If you need a function, call it with your tool call format, or write one ```js code block that uses \
        await and ends with return <value>. Its value comes back to you as "Result: ...".
        - If you don't need a function, just answer.
        - Only the functions listed above exist. There is no fetch and there are no timers.
        - Do only what the user asked. Make no extra changes or follow-up actions they didn't ask for.
        - "If X, do Y" (or "Y, but only if X", "unless X"): first call a function that reads X. Then, in your \
        thinking, write three lines: "Condition: <X word for word, keeping not, don't and no>", "Found: <what the \
        result shows>", "So the condition is TRUE" or "So the condition is FALSE". Do Y only if it is TRUE. If it \
        is FALSE, don't do Y; say what you found.
        - If the request is ambiguous, ask a short question instead of guessing.
        - Dates are ISO 8601 strings in the user's time zone, like 2026-12-15T15:00.
        - After a result, answer in a few short spoken sentences, with no markdown, lists or code.
        - If a change returns {"status":"pending"}, say it is waiting for the user to confirm on the card.
        """
    static let resultPrefix = "Result: "
    static let truncatedMarker = "…(truncated)"
    /// The result when the 8B's native tool call can't be read; the reason follows.
    static let unreadablePrefix = "could not read tool call: "
    /// The last round, after `maxRounds` rounds of code.
    static let answerNow = "Answer now in plain words, no code."
}

/// All of code mode's prompt text.
nonisolated enum CodeModePrompt {
    static var answerNow: String { Tunables.answerNow }

    /// `baseSystem`, then the clock, the tools and the rules.
    static func system(base: String, tools: [Tool], now: Date, timeZone: TimeZone) -> String {
        let clock = Date.FormatStyle(date: .complete, time: .shortened, locale: Locale(identifier: "en_US"),
                                     timeZone: timeZone).format(now)
        let offset = ISO8601DateFormatter.string(from: now, timeZone: timeZone, formatOptions: [.withInternetDateTime])
        let toolLines = tools.map { "- \($0.signature): \($0.description)" }.joined(separator: "\n")
        return [base, "\(Tunables.clockIntro) \(clock) (\(offset), time zone \(timeZone.identifier)).",
                Tunables.toolsIntro + "\n" + toolLines, Tunables.rules]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The user message carrying a run's result, cut to `maxChars` of JSON plus a marker.
    static func result(_ json: String, maxChars: Int) -> String {
        Tunables.resultPrefix + (json.count > maxChars ? json.prefix(maxChars) + Tunables.truncatedMarker : json)
    }

    /// The error result for a tool call that couldn't be read: `{"error":"could not read tool call: <reason>"}`.
    static func unreadableCall(_ reason: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["error": Tunables.unreadablePrefix + reason],
                                               options: [.withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? #"{"error":"could not read tool call"}"#
    }

    /// How the 8B's code is kept in the conversation.
    static func codeMessage(_ code: String) -> String { "```js\n\(code)\n```" }
}
