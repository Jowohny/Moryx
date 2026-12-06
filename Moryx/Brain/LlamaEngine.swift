import Foundation
import MoryxLlama

/// Numbers from the last generation.
nonisolated struct LlamaStats: Sendable {
    let promptTokens: Int
    let generatedTokens: Int
    let ttftMs: Double
    let tokensPerSecond: Double
    /// Share of drafted tokens the target accepted; nil when the DSpark drafter wasn't used.
    let draftAcceptRate: Double?
}

nonisolated enum LlamaError: LocalizedError {
    case missingModel(String)
    case loadFailed(String)
    case notLoaded
    case generateFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .missingModel(let name): "\(name) hasn't finished downloading."
        case .loadFailed(let message): "Couldn't load the model: \(message)"
        case .notLoaded: "The model isn't loaded."
        case .generateFailed(let code): "Generation failed (code \(code))."
        }
    }
}

/// One GGUF model (plus an optional DSpark drafter) running in llama.cpp on the GPU.
/// Every C call runs on the engine's own serial queue, so long generations never block Swift's thread pool.
nonisolated final class LlamaEngine: @unchecked Sendable {
    let target: ModelFile
    let draft: ModelFile?
    let contextLength: Int

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var engine: OpaquePointer? // touched only on `queue`
    private var cancelRequested = false // guarded by `lock`
    private var stats: LlamaStats? // guarded by `lock`

    init(target: ModelFile, draft: ModelFile? = nil, contextLength: Int) {
        self.target = target
        self.draft = draft
        self.contextLength = contextLength
        queue = DispatchQueue(label: "moryx.llama.\(target.id)", qos: .userInitiated)
    }

    var isLoaded: Bool { queue.sync { engine != nil } }
    var hasDraft: Bool { queue.sync { engine.map { mx_has_draft($0) } ?? false } }
    var lastStats: LlamaStats? { lock.withLock { stats } }

    /// Asks a running load or generation to stop as soon as it can.
    func cancel() { lock.withLock { cancelRequested = true } }
    private var isCancelled: Bool { lock.withLock { cancelRequested } }

    /// Loads the model (memory-mapped) onto the GPU. `progress` gets 0...1. A pending `cancel()` aborts it.
    func load(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard ModelStore.isReady(target) else { throw LlamaError.missingModel(target.filename) }
        let draftPath = draft.flatMap { ModelStore.isReady($0) ? $0.localURL.path : nil }
        lock.withLock { cancelRequested = false }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard engine == nil else { return continuation.resume() }
                let box = Unmanaged.passRetained(LoadBox(progress: progress, cancelled: { [self] in isCancelled }))
                defer { box.release() }
                var err = [CChar](repeating: 0, count: 512)
                let loaded = mx_load(target.localURL.path, draftPath, Int32(contextLength), { value, user in
                    let box = Unmanaged<LoadBox>.fromOpaque(user!).takeUnretainedValue()
                    box.progress(Double(value))
                    return !box.cancelled()
                }, box.toOpaque(), &err, Int32(err.count))
                if let loaded {
                    engine = loaded
                    continuation.resume()
                } else {
                    let message = isCancelled ? "cancelled" : String(cString: err)
                    continuation.resume(throwing: CancellationError.orLoad(message, cancelled: isCancelled))
                }
            }
        }
    }

    func unload() {
        cancel()
        queue.sync {
            if let engine { mx_free(engine) }
            engine = nil
        }
    }

    /// Streams a greedy reply as text deltas.
    func generate(system: String, user: String, maxTokens: Int, useDraft: Bool) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            lock.withLock { cancelRequested = false }
            continuation.onTermination = { [weak self] _ in self?.cancel() }
            queue.async { [self] in
                guard let engine else { return continuation.finish(throwing: LlamaError.notLoaded) }
                let box = Unmanaged.passRetained(TokenBox(emit: { continuation.yield($0) },
                                                          cancelled: { [self] in isCancelled }))
                defer { box.release() }
                var out = mx_stats()
                let code = mx_generate(engine, system, user, Int32(maxTokens), useDraft, { piece, user in
                    let box = Unmanaged<TokenBox>.fromOpaque(user!).takeUnretainedValue()
                    box.append(piece!)
                    return !box.cancelled()
                }, box.toOpaque(), &out)
                box.takeUnretainedValue().flush()
                let decodeMs = out.total_ms - out.ttft_ms
                let result = LlamaStats(
                    promptTokens: Int(out.n_prompt), generatedTokens: Int(out.n_gen), ttftMs: out.ttft_ms,
                    tokensPerSecond: decodeMs > 0 ? Double(max(out.n_gen - 1, 0)) / (decodeMs / 1000) : 0,
                    draftAcceptRate: out.draft_n > 0 ? Double(out.draft_accepted) / Double(out.draft_n) : nil)
                lock.withLock { stats = result }
                if code == 0 { continuation.finish() } else { continuation.finish(throwing: LlamaError.generateFailed(code)) }
            }
        }
    }
}

private extension CancellationError {
    static func orLoad(_ message: String, cancelled: Bool) -> Error {
        cancelled ? CancellationError() : LlamaError.loadFailed(message)
    }
}

private nonisolated final class LoadBox {
    let progress: @Sendable (Double) -> Void
    let cancelled: () -> Bool
    init(progress: @escaping @Sendable (Double) -> Void, cancelled: @escaping () -> Bool) {
        self.progress = progress
        self.cancelled = cancelled
    }
}

/// Collects token bytes and emits only complete UTF-8 text (a token can end mid-character).
private nonisolated final class TokenBox {
    let emit: (String) -> Void
    let cancelled: () -> Bool
    private var pending: [UInt8] = []

    init(emit: @escaping (String) -> Void, cancelled: @escaping () -> Bool) {
        self.emit = emit
        self.cancelled = cancelled
    }

    func append(_ piece: UnsafePointer<CChar>) {
        pending += UnsafeRawBufferPointer(start: piece, count: strlen(piece))
        if let text = String(validating: pending, as: UTF8.self) {
            pending.removeAll(keepingCapacity: true)
            if !text.isEmpty { emit(text) }
        } else if pending.count >= 8 {
            flush() // not going to become valid; send what we have
        }
    }

    func flush() {
        guard !pending.isEmpty else { return }
        emit(String(decoding: pending, as: UTF8.self))
        pending.removeAll()
    }
}
