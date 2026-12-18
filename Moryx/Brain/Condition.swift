import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// "If X, Y" / "Unless X, Y" / "If X then Y": the keyword and the condition come first.
    static let leading = #"^\s*(if|unless|only if|except if|except when|as long as|provided that|provided)\s+(.+?)(?:,|\s+then\s+)\s*\S.*$"#
    /// "Y, but only if X" / "Y if X" / "Y unless X": the condition comes last.
    static let trailing = #"^(.+?)(?:,\s*|\s+)(?:but\s+|and\s+)?(only if|if|unless|except if|except when|as long as|provided that|provided)\s+(.+?)[\s.?!]*$"#
    /// "…asking if…", "check if…": an "if" that asks a question, not a condition.
    static let askingIf = #"\b(ask|asking|asks|check|checking|see|know|wonder|wondering|tell me|find out|confirm|whether)\s*$"#
    /// Keywords that flip the condition ("do Y unless X" = do Y if not X).
    static let flippingKeywords: Set<String> = ["unless", "except if", "except when"]
    /// Negations taken out of the condition, each flipping it once, with what replaces them. Longest first; the
    /// 8B answers "is this true?" well but gets "is this not true?" wrong. Matched as whole words, any case.
    static let negations: [(String, String)] = [
        ("there is no", "there is"), ("there's no", "there's"), ("there are no", "there are"),
        ("there isn't any", "there is"), ("there aren't any", "there are"),
        ("do not", "do"), ("don't", "do"), ("does not", "does"), ("doesn't", "does"), ("did not", "did"), ("didn't", "did"),
        ("is not", "is"), ("isn't", "is"), ("are not", "are"), ("aren't", "are"), ("was not", "was"), ("wasn't", "was"),
        ("were not", "were"), ("weren't", "were"), ("am not", "am"), ("ain't", "is"),
        ("have not", "have"), ("haven't", "have"), ("has not", "has"), ("hasn't", "has"), ("had not", "had"), ("hadn't", "had"),
        ("will not", "will"), ("won't", "will"), ("would not", "would"), ("wouldn't", "would"),
        ("cannot", "can"), ("can not", "can"), ("can't", "can"), ("could not", "could"), ("couldn't", "could"),
        ("should not", "should"), ("shouldn't", "should"), ("must not", "must"), ("mustn't", "must"),
        ("need not", "need"), ("needn't", "need"),
        ("no longer", "still"), ("not yet", "already"), ("not", ""), ("never", "ever"),
        ("nothing", "something"), ("nobody", "somebody"), ("no one", "someone"), ("none", "some"),
        ("nowhere", "somewhere"), ("without", "with"), ("no", "any"),
        // Absence said without a negation word.
        ("free", "busy"), ("empty", "full"),
    ]
}

/// The condition in "if X, do Y", put as a plain question for the 8B: X with its negations taken out, and whether
/// the answer must be flipped. "If I don't have the fish market today" → "I do have the fish market today", flipped.
nonisolated struct Condition: Equatable {
    /// X with no negation in it.
    var positive: String
    /// True when X was negative (an odd number of negations, counting "unless"): met when `positive` is false.
    var flipped: Bool

    /// Nil when the request has no condition this can find.
    static func parse(_ request: String) -> Condition? {
        let text = request.replacingOccurrences(of: "’", with: "'")
        let keyword: String, clause: String
        if let g = groups(Tunables.leading, text), g.count == 2 {
            (keyword, clause) = (g[0].lowercased(), g[1])
        } else if let g = groups(Tunables.trailing, text), g.count == 3,
                  g[0].range(of: Tunables.askingIf, options: [.regularExpression, .caseInsensitive]) == nil {
            (keyword, clause) = (g[1].lowercased(), g[2])
        } else { return nil }
        var positive = clause, flips = Tunables.flippingKeywords.contains(keyword) ? 1 : 0
        for (negation, replacement) in Tunables.negations {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: negation) + "\\b"
            while let r = positive.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                positive.replaceSubrange(r, with: replacement)
                flips += 1
            }
        }
        positive = positive.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return positive.isEmpty ? nil : Condition(positive: positive, flipped: flips % 2 == 1)
    }

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
