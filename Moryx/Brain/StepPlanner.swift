import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Longer plans are cut: each step is a full 8B run.
    static let maxSteps = 5
    /// The planner's own prompt. "the summary from step 1", not "it": each step runs on its own and sees earlier
    /// steps only through conversation memory.
    /// One worked example: without it the 8B wrote how to do each thing ("retrieve", "compile", "compose", "send"),
    /// five steps that crowded out the conditional one.
    static let system = "You split a voice assistant request into the things the user asked for, in order. Each step "
        + "is one thing the user wants done, said the way they'd say it to an assistant, never how to do it: \"text Sam "
        + "the summary\" is one step even though it needs a contact lookup, and \"summarize my calendar and text it to Sam\" is two steps "
        + "(summarize; text the summary), never separate steps to fetch, compile or compose. Write one step per line, like \"1. …\". "
        + "Each step must make sense on its own: name the people, things and times it needs, and say \"the summary "
        + "from step 1\" instead of \"it\" when a step uses an earlier step's result. Keep an if / only if / unless "
        + "condition with the one step it controls, written as \"If …, …\". If the request is one thing, write one "
        + "line.\n\nExample request: Check if it'll rain Saturday and text Mia the forecast, and if I have nothing on "
        + "Sunday, add brunch with Leo at 11.\nSteps:\n1. Check the weather forecast for Saturday.\n2. Text Mia the "
        + "forecast from step 1.\n3. If I have nothing on my calendar on Sunday, add brunch with Leo at 11 AM on Sunday."
}

/// Splits a request that needs several tool families into ordered steps (each runs as its own code-mode turn).
nonisolated enum StepPlanner {
    static let maxSteps = Tunables.maxSteps
    static let system = Tunables.system

    /// Plan only when the request's parts point at two or more different tool families. One family, or parts with
    /// no tools, stay one turn (no extra 8B pass).
    static func needsPlan(partFamilies: [String?]) -> Bool {
        Set(partFamilies.compactMap { $0 }).count >= 2
    }

    /// The numbered lines of the planner's answer ("1. …" or "1) …"). No numbered line: the whole answer is one step.
    static func parse(_ text: String) -> [String] {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let numbered = lines.compactMap { line -> String? in
            guard let r = line.range(of: #"^\d+[.)]\s*"#, options: .regularExpression) else { return nil }
            let step = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
            return step.isEmpty ? nil : step
        }
        if !numbered.isEmpty { return Array(numbered.prefix(Tunables.maxSteps)) }
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return whole.isEmpty ? [] : [whole]
    }
}
