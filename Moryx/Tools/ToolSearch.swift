import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// A tool scoring at least this against any part of the request goes on the shortlist (and marks its family).
    static let shortlistMinScore: Float = 0.55
    /// A best score at least this makes it a tools turn even when d1 says answer or think…
    static let strongMatchScore: Float = 0.61
    /// …unless d1 is this sure it's a plain answer: small talk scores up to ~0.64 against the Messages tools
    /// ("Good morning!" 0.62, "Hey, how are you?" 0.61)…
    static let confidentAnswer = 0.9
    /// …but a best score this high overrides d1 whatever it says.
    static let certainMatchScore: Float = 0.70
    static let maxFamilies = 3
    static let maxShortlistTools = 12
    /// Description vectors kept across launches (each takes ~130 ms on the CPU). A new model or compute unit means
    /// new vectors: bump `vectorsVersion`.
    static let vectorsFile = URL.cachesDirectory.appending(path: "tool-vectors.json")
    static let vectorsVersion = "qwen3-embedding-0.6b-8bit-cpu-1"
}

/// What `tool-vectors.json` holds: vectors by the exact text embedded ("Family: description").
private nonisolated struct SavedVectors: Codable {
    var version: String
    var vectors: [String: [Float]]
}

nonisolated struct Shortlist: Sendable {
    var tools: [Tool]
    /// Each tool's best score over the request's parts.
    var scores: [String: Float]
    var best: Float
    /// For each part of a split request (not the whole), the family of its best tool, nil under the shortlist bar.
    var partFamilies: [String?] = []
}

/// Finds the tools a request may need: embeds the request and each of its parts, compares them with the tool
/// descriptions, and keeps whole families of the best matches.
actor ToolSearch {
    static let shared = ToolSearch()

    nonisolated static var strongMatchScore: Float { Tunables.strongMatchScore }
    nonisolated static var certainMatchScore: Float { Tunables.certainMatchScore }

    /// Description vectors by the text embedded; read from disk on first use, written back when one is added.
    private var cache: [String: [Float]]?

    /// d1 this sure of a plain answer keeps a turn out of tools (also for tools carried over from the last turn).
    nonisolated static let confidentAnswer = Tunables.confidentAnswer

    func shortlist(_ request: String, among tools: [Tool]) async throws -> Shortlist {
        let engine = EmbedEngine.shared
        var partVectors: [[Float]] = []
        for part in Self.parts(request) { partVectors.append(try await engine.embed(part, query: true)) }
        var scores: [String: Float] = [:]
        let toolVectors = try await vectors(tools)
        for (tool, vector) in zip(tools, toolVectors) {
            scores[tool.name] = partVectors.map { EmbedEngine.cosine($0, vector) }.max() ?? 0
        }
        let picked = Self.select(scores: scores, tools: tools, minScore: Tunables.shortlistMinScore,
                                 maxFamilies: Tunables.maxFamilies, maxTools: Tunables.maxShortlistTools)
        // A condition clause ("if it's sunny") names no request of its own, so it points at no family.
        let partFamilies: [String?] = zip(Self.parts(request), partVectors).dropFirst().map { text, part in
            guard !Self.isConditionPart(text) else { return nil }
            let best = zip(tools, toolVectors).map { ($0.family, EmbedEngine.cosine(part, $1)) }.max { $0.1 < $1.1 }
            return best.flatMap { $0.1 >= Tunables.shortlistMinScore ? $0.0 : nil }
        }
        return Shortlist(tools: picked, scores: scores, best: scores.values.max() ?? 0, partFamilies: partFamilies)
    }

    /// Embeds any description not saved yet (all of them once, ~3 s), so the first turn doesn't wait for it.
    func warm(_ tools: [Tool]) async throws { _ = try await vectors(tools) }

    /// How many description vectors are saved on disk (for the self-test).
    nonisolated static func savedVectorCount() -> Int {
        (try? JSONDecoder().decode(SavedVectors.self, from: Data(contentsOf: Tunables.vectorsFile)))?.vectors.count ?? 0
    }

    /// Each tool's description vector, in order: from memory, from disk, or embedded now and saved.
    private func vectors(_ tools: [Tool]) async throws -> [[Float]] {
        var all = cache ?? {
            guard let saved = try? JSONDecoder().decode(SavedVectors.self, from: Data(contentsOf: Tunables.vectorsFile)),
                  saved.version == Tunables.vectorsVersion else { return [:] }
            return saved.vectors
        }()
        var added = false
        var out: [[Float]] = []
        for tool in tools {
            let text = "\(tool.family): \(tool.description)"
            if let v = all[text] { out.append(v); continue }
            let v = try await EmbedEngine.shared.embed(text, query: false)
            all[text] = v
            out.append(v)
            added = true
        }
        cache = all
        if added, let data = try? JSONEncoder().encode(SavedVectors(version: Tunables.vectorsVersion, vectors: all)) {
            try? data.write(to: Tunables.vectorsFile, options: .atomic)
        }
        return out
    }

    /// The whole request first, then its parts split on "and"/"then" and , . ; (so "add lunch and the weather"
    /// can match tools for each half). Empty parts and duplicates are dropped.
    /// A part that is only a condition: "if …", "unless …", "but only if …", "when …".
    nonisolated static func isConditionPart(_ part: String) -> Bool {
        part.range(of: #"^(but\s+)?(only\s+)?(if|unless|when)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    nonisolated static func parts(_ request: String) -> [String] {
        let mark = "\u{1}"
        let whole = request.trimmingCharacters(in: .whitespacesAndNewlines)
        let split = whole.replacingOccurrences(of: #"\b(and|then)\b|[,.;]"#, with: mark,
                                               options: [.regularExpression, .caseInsensitive])
        var seen = Set<String>()
        return ([whole] + split.components(separatedBy: mark))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Tools at or above `minScore` mark their families; the best `maxFamilies` families each bring all their
    /// tools; the total is cut to `maxTools`, highest score first.
    nonisolated static func select(scores: [String: Float], tools: [Tool], minScore: Float,
                                   maxFamilies: Int, maxTools: Int) -> [Tool] {
        func score(_ t: Tool) -> Float { scores[t.name] ?? 0 }
        var familyBest: [String: Float] = [:]
        for t in tools where score(t) >= minScore { familyBest[t.family] = max(familyBest[t.family] ?? 0, score(t)) }
        let kept = Set(familyBest.sorted { $0.value > $1.value }.prefix(maxFamilies).map(\.key))
        return Array(tools.filter { kept.contains($0.family) }
            .sorted { score($0) > score($1) }
            .prefix(maxTools))
    }

    /// `probabilities` are d1's [answer, tools, think]. A tools turn needs a shortlist, and either d1 picked
    /// tools or the best match is strong.
    nonisolated static func isToolsTurn(probabilities: [Double], best: Float,
                                        shortlistEmpty: Bool) -> (yes: Bool, reason: String) {
        if shortlistEmpty { return (false, String(format: "no tools match (best %.2f)", best)) }
        if probabilities.count == 3, probabilities[1] == probabilities.max() { return (true, "d1") }
        let sureAnswer = probabilities.count == 3 && probabilities[0] >= Tunables.confidentAnswer
        if best >= Tunables.certainMatchScore || (best >= Tunables.strongMatchScore && !sureAnswer) {
            return (true, String(format: "match %.2f", best))
        }
        return (false, "d1 \(probabilities.map { String(format: "%.2f", $0) })")
    }
}
