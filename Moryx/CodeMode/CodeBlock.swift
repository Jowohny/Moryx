import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Characters held back at the start of each round before any reply text is shown, so a round that opens with
    /// a short line and then a code fence doesn't flash that line in the caption.
    static let answerHoldChars = 12
    static let fence = "```"
    /// LFM2.5's native tool-call markers: `<|tool_call_start|>[name(k='v'), …]<|tool_call_end|>`.
    static let toolCallStart = "<|tool_call_start|>"
    static let toolCallEnd = "<|tool_call_end|>"
    /// The caption stops at this (either marker), like at a fence.
    static let toolCallMarker = "<|tool_call"
    /// Deepest list/dict nesting the call parser reads, so a reply full of "[" can't overflow the stack.
    static let maxNestingDepth = 32
}

/// A reply that opens with a native call list but without the markers: `[name(`.
private nonisolated var bareCallStart: Regex<Substring> { /\s*\[\s*[A-Za-z_$][A-Za-z0-9_$]*\s*\(/ }
/// What may still grow into `bareCallStart`: "[", "[name", "[name ".
private nonisolated var bareCallPrefix: Regex<Substring> { /\s*(?:\[\s*(?:[A-Za-z_$][A-Za-z0-9_$]*\s*)?)?/ }

/// The 8B's code: finding it in a round's text (a fenced block or a native tool call), and keeping it out of the
/// caption.
nonisolated enum CodeBlock {
    static var fence: String { Tunables.fence }

    /// What a round's visible text asks for.
    enum Round: Equatable {
        /// No code: the text is the answer.
        case answer
        /// JavaScript to run, and how to keep the 8B's call in the conversation.
        case code(String, echo: String)
        /// A native tool call that couldn't be read, and why. Fed back as an error result.
        case unreadable(String)
        /// A fence or tool-call marker with nothing usable: the caption already stopped there, so it's no answer.
        case garbled
    }

    /// Whichever comes first, a fenced block or a native tool call (with its markers, or a reply that opens with a
    /// bare `[name(` list).
    static func read(_ text: String) -> Round {
        if let start = text.range(of: Tunables.toolCallStart),
           text.range(of: Tunables.fence).map({ start.lowerBound < $0.lowerBound }) ?? true {
            return nativeCall(text[start.upperBound...])
        }
        if text.prefixMatch(of: bareCallStart) != nil { return nativeCall(text[...]) }
        if let code = extract(text) { return .code(code, echo: CodeModePrompt.codeMessage(code)) }
        return text.contains(Tunables.fence) || text.contains(Tunables.toolCallMarker) ? .garbled : .answer
    }

    /// The call list in `body`, up to the end marker if there is one.
    private static func nativeCall(_ body: Substring) -> Round {
        var body = body
        if let end = body.range(of: Tunables.toolCallEnd) { body = body[..<end.lowerBound] }
        do throws(CallParser.Failure) {
            var parser = CallParser(body)
            let js = try javaScript(parser.calls())
            return .code(js, echo: Tunables.toolCallStart + body.trimmingCharacters(in: .whitespacesAndNewlines)
                                   + Tunables.toolCallEnd)
        } catch {
            return .unreadable(error.reason)
        }
    }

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

    /// One call: `return await name({...})`; several: `return await Promise.all([...])`. The only text in it is
    /// the validated call names and JSON from `JSONSerialization`.
    private static func javaScript(_ calls: [CallParser.Call]) throws(CallParser.Failure) -> String {
        let js = try calls.map { call throws(CallParser.Failure) in
            let args = try call.args.map { arg throws(CallParser.Failure) in try "\(json(arg.key)):\(json(arg.value))" }
            return "\(call.name)({\(args.joined(separator: ","))})"
        }
        return js.count == 1 ? "return await \(js[0])" : "return await Promise.all([\(js.joined(separator: ", "))])"
    }

    private static func json(_ value: Any) throws(CallParser.Failure) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { throw CallParser.Failure(reason: "a value can't be JSON") }
        return String(decoding: data, as: UTF8.self)
    }

    /// Feeds a round's visible text and returns what the caption may show. Nothing it returns contains "```" or
    /// "<|tool_call". A round that opens with a bare `[name(` call list shows nothing.
    struct CaptionGuard {
        private static let markers = [Tunables.fence, Tunables.toolCallMarker]
        private var held = ""
        private var streaming = false
        private var blocked = false

        mutating func feed(_ chunk: String) -> String {
            guard !blocked else { return "" }
            held += chunk
            if let marker = Self.markers.compactMap({ held.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                blocked = true
                // Before the hold fills, nothing has been shown yet and nothing will be.
                return streaming ? String(held[..<marker.lowerBound]) : ""
            }
            if !streaming {
                if held.prefixMatch(of: bareCallStart) != nil { blocked = true; return "" }
                // "[", "[calendar_li": keep holding past the usual hold until it's a call or isn't.
                if held.wholeMatch(of: bareCallPrefix) != nil { return "" }
            }
            guard streaming || held.count >= Tunables.answerHoldChars else { return "" }
            streaming = true
            // A tail like "`", "``" or "<|tool_ca" could be the start of a marker: keep it until the next chunk.
            let tail = Self.markers.map { m in (1..<m.count).last { held.hasSuffix(m.prefix($0)) } ?? 0 }.max() ?? 0
            defer { held = String(held.suffix(tail)) }
            return String(held.dropLast(tail))
        }

        /// The round ended: releases what's still held, unless a marker showed up.
        mutating func finish() -> String {
            defer { held = "" }
            return blocked ? "" : held
        }
    }
}

/// Reads LFM2.5's pythonic call list, `[name(k='v', n=1), name2(flag=True, xs=[1, 2], d={'a': None})]`, into Swift
/// values. Nothing is evaluated: strings ('…' or "…" with escapes), numbers, True/False/true/false, None/null,
/// lists and dicts (keys quoted or bare). Keyword arguments only.
private nonisolated struct CallParser {
    struct Call { var name: String; var args: [(key: String, value: Any)] }
    struct Failure: Error { var reason: String }

    private let s: [Character]
    private var i = 0
    private var depth = 0

    init(_ text: Substring) { s = Array(text) }

    private var peek: Character? { i < s.count ? s[i] : nil }

    mutating func calls() throws(Failure) -> [Call] {
        space()
        try expect("[")
        var out: [Call] = []
        try items(until: "]") { (p: inout CallParser) throws(Failure) in out.append(try p.call()) }
        guard !out.isEmpty else { throw Failure(reason: "no call") }
        return out
    }

    private mutating func call() throws(Failure) -> Call {
        let start = i
        while let c = peek, !c.isWhitespace, !"()[]{},=".contains(c) { i += 1 }
        let name = String(s[start..<i])
        guard !name.isEmpty else { throw Failure(reason: "expected a function name") }
        guard Self.isIdentifier(name) else { throw Failure(reason: "\(name) is not a function name") }
        space()
        try expect("(")
        var args: [(key: String, value: Any)] = []
        try items(until: ")") { (p: inout CallParser) throws(Failure) in
            let keyStart = p.i
            if let c = p.peek, c.isLetter || c == "_" { while let c = p.peek, c.isLetter || c.isNumber || c == "_" { p.i += 1 } }
            let key = String(p.s[keyStart..<p.i])
            p.space()
            guard !key.isEmpty, p.peek == "=" else { throw Failure(reason: "\(name) needs named arguments, like key=value") }
            p.i += 1
            p.space()
            args.append((key, try p.value()))
        }
        return Call(name: name, args: args)
    }

    private mutating func value() throws(Failure) -> Any {
        guard let c = peek else { throw Failure(reason: "the call ends early") }
        switch c {
        case "'", "\"": return try string()
        case "[", "{":
            depth += 1
            defer { depth -= 1 }
            guard depth <= Tunables.maxNestingDepth else { throw Failure(reason: "too deeply nested") }
            return try container()
        case "-", "+", ".", "0"..."9":
            let start = i
            while let d = peek, d.isNumber || "+-.eE".contains(d) { i += 1 }
            let text = String(s[start..<i])
            if let n = Int(text) { return n }
            guard let n = Double(text), n.isFinite else { throw Failure(reason: "\(text) is not a number") }
            return n
        default:
            let start = i
            while let w = peek, w.isLetter { i += 1 }
            switch String(s[start..<i]) {
            case "True", "true": return true
            case "False", "false": return false
            case "None", "null": return NSNull()
            case let word: throw Failure(reason: word.isEmpty ? "unexpected \(c)" : "unknown value \(word)")
            }
        }
    }

    /// A list or a dict, at `peek`.
    private mutating func container() throws(Failure) -> Any {
        if s[i] == "[" {
            i += 1
            var list: [Any] = []
            try items(until: "]") { (p: inout CallParser) throws(Failure) in list.append(try p.value()) }
            return list
        }
        i += 1
        var dict: [String: Any] = [:]
        try items(until: "}") { (p: inout CallParser) throws(Failure) in
            let key: String
            if let q = p.peek, q == "'" || q == "\"" { key = try p.string() } else {
                let start = p.i
                while let k = p.peek, k.isLetter || k.isNumber || k == "_" { p.i += 1 }
                key = String(p.s[start..<p.i])
                guard !key.isEmpty else { throw Failure(reason: "expected a key") }
            }
            p.space()
            try p.expect(":")
            p.space()
            dict[key] = try p.value()
        }
        return dict
    }

    private mutating func string() throws(Failure) -> String {
        let quote = s[i]
        i += 1
        var out = ""
        while let c = peek {
            i += 1
            if c == quote { return out }
            guard c == "\\" else { out.append(c); continue }
            guard let e = peek else { break }
            i += 1
            switch e {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            case "\\", "'", "\"": out.append(e)
            case "u" where i + 4 <= s.count:
                guard let code = UInt32(String(s[i..<i + 4]), radix: 16), let scalar = Unicode.Scalar(code)
                else { throw Failure(reason: "bad \\u escape") }
                out.unicodeScalars.append(scalar)
                i += 4
            default: out.append("\\"); out.append(e)
            }
        }
        throw Failure(reason: "a string is never closed")
    }

    /// Comma-separated items up to `close` (a trailing comma is fine), each read by `item`.
    private mutating func items(until close: Character,
                                _ item: (inout CallParser) throws(Failure) -> Void) throws(Failure) {
        space()
        while peek != close {
            guard peek != nil else { throw Failure(reason: "missing \(close)") }
            try item(&self)
            space()
            if peek == "," { i += 1; space() } else if peek != close {
                throw Failure(reason: peek.map { "unexpected \($0)" } ?? "missing \(close)")
            }
        }
        i += 1
    }

    private mutating func expect(_ c: Character) throws(Failure) {
        guard peek == c else { throw Failure(reason: "expected \(c)") }
        i += 1
    }

    private mutating func space() { while let c = peek, c.isWhitespace { i += 1 } }

    private static func isIdentifier(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_$][A-Za-z0-9_$]*/) != nil
    }
}
