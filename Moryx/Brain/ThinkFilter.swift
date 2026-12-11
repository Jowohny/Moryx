import Foundation

/// Hides the 8B's reasoning from a streamed reply: everything from `<think>` through `</think>` is dropped, and
/// a tag split across chunks is held back until it's clear whether it is one.
nonisolated struct ThinkFilter {
    private static let open = "<think>"
    private static let close = "</think>"

    private var pending = ""
    private var inThink = false
    /// The answer usually starts with blank lines after `</think>`; they're dropped.
    private var dropLeadingSpace = false

    /// Feeds one streamed chunk and returns the text that is safe to show.
    mutating func feed(_ chunk: String) -> String {
        pending += chunk
        var visible = ""
        while true {
            if inThink {
                if let end = pending.range(of: Self.close) {
                    pending = String(pending[end.upperBound...])
                    inThink = false
                    dropLeadingSpace = true
                    continue
                }
                pending = String(pending.suffix(Self.heldLength(pending, tag: Self.close)))
                return visible
            }
            if dropLeadingSpace {
                pending = String(pending.drop { $0.isWhitespace })
                if pending.isEmpty { return visible }
                dropLeadingSpace = false
            }
            let start = pending.range(of: Self.open), stray = pending.range(of: Self.close)
            if let stray, start.map({ stray.lowerBound < $0.lowerBound }) ?? true {
                // A `</think>` with no opening tag: drop the tag itself.
                visible += pending[..<stray.lowerBound]
                pending = String(pending[stray.upperBound...])
                continue
            }
            if let start {
                visible += pending[..<start.lowerBound]
                pending = String(pending[start.upperBound...])
                inThink = true
                continue
            }
            let held = max(Self.heldLength(pending, tag: Self.open), Self.heldLength(pending, tag: Self.close))
            visible += pending.dropLast(held)
            pending = String(pending.suffix(held))
            return visible
        }
    }

    /// The stream ended: releases held text that turned out not to be a tag. An unclosed think block is dropped.
    mutating func finish() -> String {
        defer { pending = "" }
        if inThink { return "" }
        return dropLeadingSpace ? String(pending.drop { $0.isWhitespace }) : pending
    }

    /// Length of the longest end of `text` that could be the start of `tag`.
    private static func heldLength(_ text: String, tag: String) -> Int {
        for k in stride(from: min(tag.count - 1, text.count), to: 0, by: -1) where text.hasSuffix(tag.prefix(k)) {
            return k
        }
        return 0
    }
}
