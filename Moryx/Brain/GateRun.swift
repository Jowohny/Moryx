import Foundation
import Observation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// A long reply keeps the 8B decoding nonstop while the sphere animates.
    static let gatePrompt = "Tell me a long, detailed story about a lighthouse keeper. Keep going."
    static let gateSeconds: Double = 30
    static let maxTokensPerRound = 1_024
    static let sampleEvery: Double = 0.5
    /// Pass lines: the sphere's 95th-percentile frame time and dropped frames while the 8B runs.
    static let maxP95Ms = 9.5
    static let maxDroppedPercent = 2.0
    /// Longest wait for the brain to finish loading before the run gives up.
    static let loadTimeout: Double = 180
    /// How long the result overlay stays on the main screen.
    static let overlaySeconds: Double = 8
    static let storeKey = "gate.results"
}

nonisolated struct GateResult: Codable, Sendable {
    var finished = false
    var frame = FrameReport(frames: 0, p95Ms: 0, droppedPercent: 0)
    var tokensPerSecond = 0.0
    var ttftMs = 0.0
    var tokens = 0
    var peakFootprintMB = 0.0
    /// Memory pinned system-wide (the 8B's GPU weights count here, not in the footprint).
    var peakWiredMB = 0.0
    var d1Passed = false
    var d1Summary = ""
    var embedPassed = false
    var embedSummary = ""
    /// d1 and the tool finder were still loaded at the end (System 1 is never unloaded).
    var system1StillLoaded = false
    var error: String?

    var passed: Bool {
        finished && error == nil && frame.p95Ms <= Tunables.maxP95Ms && frame.droppedPercent < Tunables.maxDroppedPercent
            && d1Passed && embedPassed && system1StillLoaded
    }
}

/// Sub-project 1's gate: with Moryx open and the sphere at its busiest, run System 1's checks, then let the
/// 8B write nonstop for 30 s while recording frame timing and memory. Results persist before the run starts,
/// so a run that iOS kills shows up as unfinished on the next launch.
@MainActor
@Observable
final class GateRun {
    static let shared = GateRun()

    private(set) var running = false
    private(set) var status = ""
    private(set) var result: GateResult? = GateRun.stored()
    /// Set when a run ends; the main screen shows it briefly.
    private(set) var overlay: GateResult?

    func start() {
        guard !running else { return }
        Task { await run() }
    }

    func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        var r = GateResult()
        save(r)
        do {
            try await prepare()
            status = "System 1 checks…"
            let d1 = try await D1Checks.run()
            r.d1Passed = d1.passed
            r.d1Summary = String(format: "confident wrong %d · drift %.3f · %.0f ms", d1.confidentWrong, d1.maxDrift,
                                 d1.medianMs)
            let embed = try await EmbedChecks.run()
            r.embedPassed = embed.passed
            r.embedSummary = String(format: "wrong top %d · drift %.3f · %.0f ms", embed.wrongTop, embed.maxDrift,
                                    embed.medianMs)
            save(r)

            status = "8B writing for \(Int(Tunables.gateSeconds)) s…"
            HarnessModel.shared.state = .thinking
            try await generateWhileRecording(into: &r)
            let d1Loaded = await D1Engine.shared.isLoaded, embedLoaded = await EmbedEngine.shared.isLoaded
            r.system1StillLoaded = d1Loaded && embedLoaded
            r.finished = true
        } catch {
            r.error = error.localizedDescription
            r.finished = true
        }
        HarnessModel.shared.state = .listening
        status = ""
        save(r)
        show(r)
    }

    /// Opens Moryx if it's closed and waits for both systems to load.
    private func prepare() async throws {
        let model = HarnessModel.shared, brain = BrainEngine.shared
        if model.phase == .resting || model.phase == .exiting { model.toggle() }
        status = "Waiting for the brain…"
        let deadline = Date.now.addingTimeInterval(Tunables.loadTimeout)
        while brain.phase != .ready || !brain.system2Ready {
            if case .failed(let message) = brain.phase { throw GateError.brain(message) }
            if brain.phase == .ready && !brain.system2Ready { throw GateError.brain("the 8B didn't load") }
            if Date.now > deadline { throw GateError.brain("loading took over \(Int(Tunables.loadTimeout)) s") }
            try await Task.sleep(for: .seconds(0.2))
        }
    }

    @ObservationIgnored private var peakFootprint = 0.0
    @ObservationIgnored private var peakWired = 0.0

    private func generateWhileRecording(into r: inout GateResult) async throws {
        let engine = System2Engine.shared
        peakFootprint = 0
        peakWired = 0
        let sampler = Task {
            while !Task.isCancelled {
                peakFootprint = max(peakFootprint, Memory.footprintMB())
                peakWired = max(peakWired, Memory.wiredMB())
                try? await Task.sleep(for: .seconds(Tunables.sampleEvery))
            }
        }
        defer {
            sampler.cancel()
            r.peakFootprintMB = peakFootprint
            r.peakWiredMB = peakWired
        }
        let stop = Date.now.addingTimeInterval(Tunables.gateSeconds)
        let watchdog = Task.detached {
            try? await Task.sleep(for: .seconds(Tunables.gateSeconds))
            if !Task.isCancelled { engine.cancel() }
        }
        defer { watchdog.cancel() }

        FrameStats.shared.begin()
        var decodeSeconds = 0.0
        while Date.now < stop {
            for try await _ in engine.generate(system: "", user: Tunables.gatePrompt,
                                               maxTokens: Tunables.maxTokensPerRound) {}
            guard let s = engine.lastStats else { break }
            if r.ttftMs == 0 { r.ttftMs = s.ttftMs }
            r.tokens += s.generatedTokens
            if s.tokensPerSecond > 0 { decodeSeconds += Double(max(s.generatedTokens - 1, 0)) / s.tokensPerSecond }
        }
        r.frame = FrameStats.shared.end()
        r.tokensPerSecond = decodeSeconds > 0 ? Double(r.tokens) / decodeSeconds : 0
    }

    private func show(_ r: GateResult) {
        result = r
        overlay = r
        Task {
            try? await Task.sleep(for: .seconds(Tunables.overlaySeconds))
            overlay = nil
        }
    }

    private func save(_ r: GateResult) {
        result = r
        UserDefaults.standard.set(try? JSONEncoder().encode(r), forKey: Tunables.storeKey)
    }

    private static func stored() -> GateResult? {
        guard let data = UserDefaults.standard.data(forKey: Tunables.storeKey) else { return nil }
        return try? JSONDecoder().decode(GateResult.self, from: data)
    }
}

nonisolated enum GateError: LocalizedError {
    case brain(String)
    var errorDescription: String? {
        switch self {
        case .brain(let message): "Brain not ready: \(message)"
        }
    }
}

/// Memory numbers for the gate.
nonisolated enum Memory {
    /// What iOS charges Moryx for (memory-mapped model weights aren't in it).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1e6
    }

    /// Memory pinned across the whole phone.
    static func wiredMB() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        return Double(UInt64(stats.wire_count) * 16_384) / 1e6 // iPhone page size
    }
}
