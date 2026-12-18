import CoreML
import Foundation
import Tokenizers

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Qwen3-Embedding puts a task instruction before queries only; documents (tool descriptions) go in bare.
    static let queryInstruction = "Instruct: Find the tools an assistant needs for this request\nQuery: "
    /// The CPU, full time: on some launches the Neural Engine copy came out broken (a ~60 s load at ~2.2 GB, then
    /// vectors near 0, so no tool matched). The CPU copy is always right, loads in ~2 s at ~165 MB, and takes
    /// ~130 ms an embedding instead of ~17 (tool descriptions are saved to disk, see `ToolSearch`).
    static let computeUnits: MLComputeUnits = .cpuOnly
}

nonisolated enum EmbedError: LocalizedError {
    case missingModel

    var errorDescription: String? {
        switch self {
        case .missingModel: "The tool finder hasn't finished downloading."
        }
    }
}

/// Tool retrieval: Qwen3-Embedding-0.6B (8-bit Core ML) on the CPU. Turns a request or a tool
/// description into a 1024-number vector; tools whose vectors point the same way as the request's are the
/// likely ones. The package pools the last token and L2-normalizes, so a dot product is the cosine.
actor EmbedEngine {
    static let shared = EmbedEngine()

    /// The package's one fixed input length. Longer text keeps its last tokens (the pooled end-of-text token).
    private static let positions = 128
    /// Qwen3's end-of-text token, used as padding on the left.
    private static let padToken: Int32 = 151_643

    private var tokenizer: (any Tokenizer)?
    private var model: MLModel?

    var isLoaded: Bool { tokenizer != nil && model != nil }

    /// Concurrent callers share one load (actor methods interleave at each await, so without this two
    /// callers would each load a full copy).
    private var loading: Task<Void, Error>?

    /// Compiles the downloaded package on first use, then loads it onto the CPU.
    func load() async throws {
        if isLoaded { return }
        if let loading { return try await loading.value }
        let task = Task { try await loadNow() }
        loading = task
        defer { loading = nil }
        try await task.value
    }

    private func loadNow() async throws {
        guard ModelStore.embed.allSatisfy(ModelStore.isReady) else { throw EmbedError.missingModel }
        let compiled = try await ModelStore.compiledModel(package: ModelStore.embedPackage,
                                                          compiled: ModelStore.embedCompiled)
        if tokenizer == nil {
            let folder = ModelStore.directory.appending(path: ModelStore.embedTokenizer, directoryHint: .isDirectory)
            tokenizer = try await AutoTokenizer.from(modelFolder: folder)
        }
        let config = MLModelConfiguration()
        config.computeUnits = Tunables.computeUnits
        model = try await MLModel.load(contentsOf: compiled, configuration: config)
    }

    /// Debug only: the app keeps System 1 loaded (see `BrainEngine`), because reloading after an unload made the
    /// Neural Engine hold far more memory.
    func unload() {
        model = nil
    }

    /// A unit-length vector. `query: true` for what the user said, `false` for a tool description.
    func embed(_ text: String, query: Bool) async throws -> [Float] {
        try await load()
        guard let tokenizer else { throw EmbedError.missingModel }
        // The tokenizer appends the end-of-text token the model pools on.
        let ids = tokenizer.encode(text: query ? Tunables.queryInstruction + text : text).suffix(Self.positions)
        let n = Self.positions
        let inputIDs = try MLMultiArray(shape: [1, NSNumber(value: n)], dataType: .int32)
        let mask = try MLMultiArray(shape: [1, NSNumber(value: n)], dataType: .int32)
        let idp = inputIDs.dataPointer.bindMemory(to: Int32.self, capacity: n)
        let mp = mask.dataPointer.bindMemory(to: Int32.self, capacity: n)
        let start = n - ids.count // left padding
        for i in 0..<n {
            idp[i] = i < start ? Self.padToken : Int32(ids[ids.startIndex + i - start])
            mp[i] = i < start ? 0 : 1
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["input_ids": inputIDs, "attention_mask": mask])
        // MLModel isn't Sendable; it is only ever used from this actor.
        nonisolated(unsafe) let model = model!
        let output = try await model.prediction(from: input).featureValue(for: "embedding")!.multiArrayValue!
        let vector = (0..<output.count).map { output[$0].floatValue }
        if vector.contains(where: { !$0.isFinite }) { BrainEvents.note("tool finder: non-finite embedding for \(text.prefix(60))") }
        return vector
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
