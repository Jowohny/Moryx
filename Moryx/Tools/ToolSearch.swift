import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// A tool scoring at least this against any part of the request goes on the shortlist (and marks its family).
    static let shortlistMinScore: Float = 0.55
    /// A best score at least this makes it a tools turn even when d1 says answer or think.
    static let strongMatchScore: Float = 0.61
    static let maxFamilies = 3
    static let maxShortlistTools = 12
}

nonisolated struct Shortlist: Sendable {
    var tools: [Tool]
    /// Each tool's best score over the request's parts.
    var scores: [String: Float]
    var best: Float
}

/// Finds the tools a request may need: embeds the request and each of its parts, compares them with the tool
/// descriptions, and keeps whole families of the best matches.
actor ToolSearch {
    static let shared = ToolSearch()

    nonisolated static var strongMatchScore: Float { Tunables.strongMatchScore }

    /// Description vectors by `name + description.hashValue`.
    private var cache: [String: [Float]] = [:]

    func shortlist(_ request: String, among tools: [Tool]) async throws -> Shortlist {
        let engine = EmbedEngine.shared
        var partVectors: [[Float]] = []
        for part in Self.parts(request) { partVectors.append(try await engine.embed(part, query: true)) }
        var scores: [String: Float] = [:]
        for tool in tools {
            let key = tool.name + String(tool.description.hashValue)
            let vector: [Float]
            if let cached = cache[key] { vector = cached } else {
                vector = try await engine.embed("\(tool.family): \(tool.description)", query: false)
                cache[key] = vector
            }
            scores[tool.name] = partVectors.map { EmbedEngine.cosine($0, vector) }.max() ?? 0
        }
        let picked = Self.select(scores: scores, tools: tools, minScore: Tunables.shortlistMinScore,
                                 maxFamilies: Tunables.maxFamilies, maxTools: Tunables.maxShortlistTools)
        return Shortlist(tools: picked, scores: scores, best: scores.values.max() ?? 0)
    }

    /// The whole request first, then its parts split on "and"/"then" and , . ; (so "add lunch and the weather"
    /// can match tools for each half). Empty parts and duplicates are dropped.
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
        if shortlistEmpty { return (false, "no tools match") }
        if probabilities.count == 3, probabilities[1] == probabilities.max() { return (true, "d1") }
        if best >= Tunables.strongMatchScore { return (true, String(format: "match %.2f", best)) }
        return (false, "d1 \(probabilities.map { String(format: "%.2f", $0) })")
    }
}
