import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    static let contextLength = 8192
    static let maxResponseTokens = 512
}

/// System 2: LFM2.5-8B-A1B (Q4_K_M) in llama.cpp on the GPU. Writes every reply.
/// (The DSpark drafter was tried and removed: slower on the phone in every setting, 2026-12-06.)
nonisolated enum System2Engine {
    static let shared = LlamaEngine(target: ModelStore.system2, contextLength: Tunables.contextLength)
    static let maxResponseTokens = Tunables.maxResponseTokens
}
