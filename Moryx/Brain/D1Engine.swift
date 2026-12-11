import CoreML
import Foundation
import Tokenizers

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Below this top probability d1 is unsure, and the caller should escalate instead of acting on the pick.
    static let unsureBelow = 0.55
    /// Neural Engine first; Core ML falls back to the CPU for the few ops the Neural Engine can't run.
    static let computeUnits: MLComputeUnits = .cpuAndNeuralEngine
}

/// A question for d1: yes/no (`noul`), pick one of named options (`choice`), or rate on levels (`score`).
nonisolated struct D1Question: Sendable {
    enum Kind: Int32, Sendable { case choice = 0, score = 1, noul = 2 }

    let kind: Kind
    let instructions: String
    /// Option texts in the model's order (prompt.py `render_options`). A noul is [false, true].
    let optionTexts: [String]

    /// Options as (name, description), in order. An empty description sends the name alone.
    static func choice(_ instructions: String, _ options: [(name: String, description: String)]) -> D1Question {
        D1Question(kind: .choice, instructions: instructions,
                   optionTexts: options.map { $0.description.isEmpty ? $0.name : "\($0.name): \($0.description)" })
    }

    /// Levels lowest first (2 to 8).
    static func score(_ instructions: String, levels: [String]) -> D1Question {
        D1Question(kind: .score, instructions: instructions,
                   optionTexts: levels.enumerated().map { "level \($0.offset): \($0.element)" })
    }

    static func noul(_ instructions: String) -> D1Question {
        D1Question(kind: .noul, instructions: instructions,
                   optionTexts: ["false: no, the statement does not hold", "true: yes, the statement holds"])
    }

    /// The publisher's calibration temperature (config.json `temperatures`, keyed by type and option count).
    var temperature: Double {
        let k = optionTexts.count
        switch kind {
        case .noul: return 1.6663223505020142
        case .choice: return k <= 2 ? 1.7465145587921143 : k <= 5 ? 1.3998981714248657 : 1.1751071214675903
        case .score: return (3...5).contains(k) ? 1.7301132678985596 : 1.0
        }
    }
}

nonisolated struct D1Answer: Sendable {
    /// Calibrated probabilities in the question's option order (a noul is [no, yes]).
    let probabilities: [Double]
    var top: Int { probabilities.indices.max { probabilities[$0] < probabilities[$1] }! }
    var confidence: Double { probabilities[top] }
    var isUnsure: Bool { confidence < Tunables.unsureBelow }
    static let unsureBelow = Tunables.unsureBelow
}

nonisolated enum D1Error: LocalizedError {
    case missingModel
    case tooLong(Int)
    case tooManyOptions(Int)
    case tokenizer(String)

    var errorDescription: String? {
        switch self {
        case .missingModel: "d1 hasn't finished downloading."
        case .tooLong(let n): "The question needs \(n) tokens; d1 takes at most 256."
        case .tooManyOptions(let k): "d1 takes at most 8 options, got \(k)."
        case .tokenizer(let message): "d1's tokenizer: \(message)"
        }
    }
}

/// System 1: d1-omni-600M's text path (Liquid AI; Core ML conversion by FluidInference) on the Neural Engine.
/// One forward pass reads a probability for every option; nothing is generated. Prompt layout follows the
/// publisher's prompt.py at revision 02b55d70.
actor D1Engine {
    static let shared = D1Engine()

    /// Core ML functions loaded from the package: (positions, option slots). The package also has (64, 2),
    /// (128, 2), (256, 2), (128, 8) and batch-of-8 functions. Only one is loaded: from the Neural Engine's cache
    /// (every launch after the first) each loaded function holds its own copy of the weights, so all five took
    /// about 4.4 GB and left no room for the 8B (2026-12-10). (256, 8) fits every question Moryx asks.
    private static let functions = [(256, 8)]
    private static let maxPositions = 256

    private var tokenizer: (any Tokenizer)?
    private var ids: [String: Int] = [:]
    private var models: [String: MLModel] = [:]

    var isLoaded: Bool { tokenizer != nil && models.count == Self.functions.count }

    /// Concurrent callers share one load (actor methods interleave at each await, so without this two
    /// callers would each load a full copy).
    private var loading: Task<Void, Error>?

    /// Compiles the downloaded package on first use, then loads the tokenizer and every function onto the
    /// Neural Engine. The first load after a download takes tens of seconds (the OS compiles for the Neural
    /// Engine and caches it); later loads are fast.
    func load() async throws {
        if isLoaded { return }
        if let loading { return try await loading.value }
        let task = Task { try await loadNow() }
        loading = task
        defer { loading = nil }
        try await task.value
    }

    private func loadNow() async throws {
        guard ModelStore.d1.allSatisfy(ModelStore.isReady) else { throw D1Error.missingModel }
        let compiled = try await ModelStore.compiledModel(package: ModelStore.d1Package, compiled: ModelStore.d1Compiled)
        if tokenizer == nil { try await loadTokenizer() }
        for (positions, slots) in Self.functions where models[Self.name(positions, slots)] == nil {
            let config = MLModelConfiguration()
            config.computeUnits = Tunables.computeUnits
            config.functionName = Self.name(positions, slots)
            models[config.functionName!] = try await MLModel.load(contentsOf: compiled, configuration: config)
        }
    }

    /// Debug only: the app keeps System 1 loaded (see `BrainEngine`), because reloading after an unload made the
    /// Neural Engine hold far more memory.
    func unload() {
        models = [:]
    }

    func decide(state: String, question: D1Question) async throws -> D1Answer {
        try await load()
        let k = question.optionTexts.count
        guard k <= 8 else { throw D1Error.tooManyOptions(k) }
        let (tokens, markers) = try encode(state: state, question: question)
        guard let (positions, slots) = Self.functions.first(where: { $0.1 >= k && $0.0 >= tokens.count }) else {
            throw D1Error.tooLong(tokens.count)
        }
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "input_ids": Self.int32(tokens, length: positions),
            "attention_mask": Self.int32(Array(repeating: 1, count: tokens.count), length: positions),
            "marker_pos": Self.int32(markers, length: slots),
            "marker_mask": Self.int32(Array(repeating: 1, count: k), length: slots),
            "qtype": Self.int32([Int(question.kind.rawValue)], length: 1, rank1: true),
        ])
        // MLModel isn't Sendable; each function's model is only ever used from this actor.
        nonisolated(unsafe) let model = models[Self.name(positions, slots)]!
        let output = try await model.prediction(from: input)
        let logits = output.featureValue(for: "logits")!.multiArrayValue!
        let z = (0..<k).map { logits[[0, NSNumber(value: $0)]].doubleValue / question.temperature }
        let top = z.max()!
        let e = z.map { exp($0 - top) }
        let sum = e.reduce(0, +)
        return D1Answer(probabilities: e.map { $0 / sum })
    }

    // MARK: Prompt (prompt.py `encode`, text only, max_len = 256)

    private func encode(state: String, question: D1Question) throws -> (tokens: [Int], markers: [Int]) {
        guard let tokenizer, let bos = ids["<|startoftext|>"], let stateID = ids["<|reserved_7|>"],
              let q = ids["<|reserved_8|>"], let opt = ids["<|reserved_9|>"], let optEnd = ids["<|reserved_10|>"],
              let decide = ids["<|reserved_11|>"], let mask = ids["<|mask|>"] else { throw D1Error.missingModel }
        func enc(_ text: String) -> [Int] {
            text.isEmpty ? [] : tokenizer.encode(text: Self.escape(text), addSpecialTokens: false)
        }
        let maxLen = Self.maxPositions, k = question.optionTexts.count
        let budget = max(96, min(k * 24 + 32, maxLen / 2))
        let perOption = max(2, (budget - 3 * k) / k)
        var body = Array(([q] + enc(question.instructions)).prefix(max(16, budget)))
        var markers: [Int] = []
        for text in question.optionTexts {
            markers.append(body.count + 1)
            body += [opt, mask] + enc(" " + text).prefix(perOption) + [optEnd]
        }
        body.append(decide)
        let room = max(0, maxLen - body.count - 2)
        let stateIDs = [stateID] + enc(state).prefix(room)
        let tokens = Array(([bos] + stateIDs + body).prefix(maxLen))
        markers = markers.map { $0 + 1 + stateIDs.count }
        guard markers.last! < maxLen else { throw D1Error.tooLong(markers.last! + 1) }
        return (tokens, markers)
    }

    /// prompt.py `escape`: `<|name|>` becomes `<¦name¦>`, so text can never forge a delimiter or marker token.
    static func escape(_ text: String) -> String {
        text.replacing(/<\|([A-Za-z0-9_]+)\|>/) { "<\u{00A6}\($0.1)\u{00A6}>" }
    }

    // MARK: Loading

    private func loadTokenizer() async throws {
        let folder = ModelStore.directory.appending(path: ModelStore.d1Tokenizer, directoryHint: .isDirectory)
        let tok = try await AutoTokenizer.from(modelFolder: folder)
        var found: [String: Int] = [:]
        for token in ["<|startoftext|>", "<|mask|>", "<|reserved_7|>", "<|reserved_8|>", "<|reserved_9|>",
                      "<|reserved_10|>", "<|reserved_11|>"] {
            guard let id = tok.convertTokenToId(token), tok.encode(text: token, addSpecialTokens: false) == [id] else {
                throw D1Error.tokenizer("\(token) isn't a single token")
            }
            found[token] = id
        }
        ids = found
        tokenizer = tok
    }

    private static func name(_ positions: Int, _ slots: Int) -> String { "L\(positions)_K\(slots)_B1" }

    private static func int32(_ values: [Int], length: Int, rank1: Bool = false) throws -> MLMultiArray {
        let shape: [NSNumber] = rank1 ? [NSNumber(value: length)] : [1, NSNumber(value: length)]
        let array = try MLMultiArray(shape: shape, dataType: .int32)
        let pointer = array.dataPointer.bindMemory(to: Int32.self, capacity: length)
        for i in 0..<length { pointer[i] = i < values.count ? Int32(values[i]) : 0 }
        return array
    }
}
