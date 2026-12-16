import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Characters held back at the start of each round before any reply text is shown, so a round that opens with
    /// a short line and then a code fence doesn't flash that line in the caption.
    static let answerHoldChars = 12
    static let fence = "```"
}

/// The 8B's code block: finding it in a round's text, and keeping it out of the caption.
nonisolated enum CodeBlock {
    static var fence: String { Tunables.fence }

    /// The first fenced block, whatever its tag (`js`, `JS`, `JavaScript`, `python`…; anything that isn't
    /// JavaScript fails in the sandbox and the 8B sees the error). Also the one-line form ```js return 1```.
    /// A block left open (the 8B ran out of tokens) runs to the end of the text.
    static func extract(_ text: String) -> String? {
        // A tag on its own line (any word), or `js`/`javascript` followed by code on the same line, or no tag.
        let fenced = #/```(?:[\w+.#-]*[ \t]*\n|(?i:javascript|js)[ \t]+|[ \t]*)([\s\S]*?)(?:```|\z)/#
        guard let match = text.firstMatch(of: fenced) else { return nil }
        let code = match.1.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }

    /// Feeds a round's visible text and returns what the caption may show. Nothing it returns contains "```".
    struct CaptionGuard {
        private var held = ""
        private var streaming = false
        private var blocked = false

        mutating func feed(_ chunk: String) -> String {
            guard !blocked else { return "" }
            held += chunk
            if let fence = held.range(of: Tunables.fence) {
                blocked = true
                // Before the hold fills, nothing has been shown yet and nothing will be.
                return streaming ? String(held[..<fence.lowerBound]) : ""
            }
            guard streaming || held.count >= Tunables.answerHoldChars else { return "" }
            streaming = true
            // A trailing "`" or "``" could be the start of a fence: keep it until the next chunk.
            let tail = held.reversed().prefix { $0 == "`" }.count
            defer { held = String(held.suffix(tail)) }
            return String(held.dropLast(tail))
        }

        /// The round ended: releases what's still held, unless a fence showed up.
        mutating func finish() -> String {
            defer { held = "" }
            return blocked ? "" : held
        }
    }
}
