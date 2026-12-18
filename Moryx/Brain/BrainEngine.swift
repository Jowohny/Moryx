import Foundation
import Observation
import UIKit

// MARK: - Tunables
private enum Tunables {
    /// After leaving the app, keep the models this long (a quick app switch shouldn't unload them), then free
    /// them: iOS kills the biggest background apps first. iOS gives a background task about 30 s.
    static let backgroundGrace: Double = 25
    /// Load System 2 only if at least this much memory is free for Moryx once System 1 is loaded. The 8B is
    /// memory-mapped (its weights don't count); this covers its working memory (about 300 MB) plus headroom.
    static let system2MinAvailableMB = 1_000
}

/// Brain lifecycle events (turn on, each model load, background, memory warnings) for local debugging tools.
/// Nothing listens in the app itself.
nonisolated enum BrainEvents {
    nonisolated(unsafe) static var sink: (@Sendable (String) -> Void)?
    static func note(_ event: String) { sink?(event) }
}

/// Loads the models: System 1 (the tool finder and d1, Neural Engine) and System 2 (the 8B, GPU).
/// Moryx turning on loads them, smallest first, one at a time (loading together stacks their peaks).
/// Turning off unloads the 8B, and so does staying in the background past `backgroundGrace`.
/// System 1 stays loaded for the life of the app (about 0.6 GB): reloading d1 after an unload made the
/// Neural Engine hold about 3.8 GB instead of 0.1 GB (each of its 5 functions got its own weights; measured
/// 2026-12-08), which left no room for the 8B.
@MainActor
@Observable
final class BrainEngine {
    static let shared = BrainEngine()

    enum Phase: Equatable { case unloaded, loading, ready, failed(String) }

    private(set) var phase: Phase = .unloaded
    /// 0...1 while loading, weighted by each model's size. Never goes backwards during one load.
    private(set) var progress: Double = 0
    private(set) var system1Ready = false
    private(set) var system2Ready = false
    /// Stored (not read from disk on every access) so views update when the download finishes.
    private(set) var system2Missing = !ModelStore.isReady(ModelStore.system2)
    /// The last load skipped System 2 because the phone was short on memory.
    private(set) var system2SkippedForMemory = false

    private var loadTask: Task<Void, Never>?
    /// The last unload; a new load waits for it so it can't be unloaded right after it finishes.
    private var unloadTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundTimer: Task<Void, Never>?
    @ObservationIgnored private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    func turnOn() {
        switch phase {
        case .unloaded, .failed: break
        case .loading, .ready: return
        }
        BrainEvents.note("turn on")
        phase = .loading
        progress = 0
        system2SkippedForMemory = false
        let previousUnload = unloadTask
        loadTask = Task {
            await previousUnload?.value
            await load()
        }
    }

    func turnOff() {
        BrainEvents.note("turn off")
        let load = loadTask
        loadTask = nil
        load?.cancel()
        System2Engine.shared.cancel()
        phase = .unloaded
        progress = 0
        system2Ready = false
        let previousUnload = unloadTask
        unloadTask = Task.detached {
            await previousUnload?.value
            await load?.value
            System2Engine.shared.unload()
            BrainEvents.note("8B unloaded")
        }
    }

    /// iOS is short on memory while Moryx is in the background: free the 8B now. Moryx stays on, so it loads
    /// again (with the warm-up) when the user comes back.
    func memoryWarningInBackground() {
        BrainEvents.note("memory warning in background")
        unloadThenEndBackgroundTime()
    }

    /// The app left the screen: free the models after `backgroundGrace`, or sooner if iOS ends the time.
    func enteredBackground() {
        BrainEvents.note("entered background")
        guard phase != .unloaded, backgroundTimer == nil else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "Unload models") {
            Task { @MainActor in BrainEngine.shared.backgroundGraceEnded(expired: true) }
        }
        backgroundTimer = Task {
            try? await Task.sleep(for: .seconds(Tunables.backgroundGrace))
            guard !Task.isCancelled else { return }
            backgroundGraceEnded()
        }
    }

    /// Back on screen within the grace period: keep everything loaded.
    func enteredForeground() {
        BrainEvents.note("entered foreground")
        endBackgroundGrace()
    }

    /// After a download finishes: do d1's and the tool finder's slow first load (d1's Neural Engine compile, about
    /// a minute after an install; the tool finder's description vectors) now, so turning Moryx on later is quick. They stay loaded.
    /// If Moryx is already on without the 8B (it was still downloading), reload so the 8B comes in too.
    func prepareAfterDownload() {
        system2Missing = !ModelStore.isReady(ModelStore.system2)
        Task {
            try? await EmbedEngine.shared.load()
            try? await ToolSearch.shared.warm(ToolRegistry.families.values.flatMap { $0 })
            try? await D1Engine.shared.load()
            let d1 = await D1Engine.shared.isLoaded, embed = await EmbedEngine.shared.isLoaded
            system1Ready = d1 && embed
            if phase == .ready, !system2Ready, !system2Missing {
                turnOff()
                turnOn()
            }
        }
    }

    /// The background task's time ran out (iOS needs it ended now) or our grace timer fired.
    private func backgroundGraceEnded(expired: Bool = false) {
        BrainEvents.note("background grace ended\(expired ? " (expired)" : "")")
        guard backgroundTimer != nil || backgroundTaskID != .invalid else { return }
        if expired {
            turnOff()
            endBackgroundGrace()
        } else {
            unloadThenEndBackgroundTime()
        }
    }

    /// Unload the 8B, and hand the background time back only once it's actually freed: ending it first lets
    /// iOS suspend Moryx while it still holds the 8B, which is what gets a background app killed.
    private func unloadThenEndBackgroundTime() {
        backgroundTimer?.cancel()
        backgroundTimer = nil
        turnOff()
        let id = backgroundTaskID, unload = unloadTask
        backgroundTaskID = .invalid
        guard id != .invalid else { return }
        Task {
            await unload?.value
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func endBackgroundGrace() {
        backgroundTimer?.cancel()
        backgroundTimer = nil
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // Per-load bookkeeping for `progress`: each model's weight (its bytes, 0 when it can't load) and how far it got.
    @ObservationIgnored private var weights = (system2: 0.0, d1: 0.0, embed: 0.0)
    @ObservationIgnored private var done = (system2: 0.0, d1: 0.0, embed: 0.0)

    private func report(system2: Double? = nil, d1: Double? = nil, embed: Double? = nil) {
        guard phase == .loading else { return }
        if let system2 { done.system2 = max(done.system2, system2) }
        if let d1 { done.d1 = d1 }
        if let embed { done.embed = embed }
        let total = max(weights.system2 + weights.d1 + weights.embed, 1)
        let value = (weights.system2 * done.system2 + weights.d1 * done.d1 + weights.embed * done.embed) / total
        progress = max(progress, min(value, 1))
    }

    private func load() async {
        system2Missing = !ModelStore.isReady(ModelStore.system2)
        let loadSystem2 = !system2Missing
        let loadD1 = ModelStore.d1.allSatisfy(ModelStore.isReady)
        let loadEmbed = ModelStore.embed.allSatisfy(ModelStore.isReady)
        let bytes = { (files: [ModelFile]) in Double(files.reduce(0) { $0 + $1.bytes }) }
        weights = (loadSystem2 ? bytes([ModelStore.system2]) : 0, loadD1 ? bytes(ModelStore.d1) : 0,
                   loadEmbed ? bytes(ModelStore.embed) : 0)
        done = (0, 0, 0)

        do {
            // Smallest first, one at a time.
            if loadEmbed {
                try await EmbedEngine.shared.load()
                try Task.checkCancellation()
                report(embed: 1)
                BrainEvents.note("tool finder loaded")
                try await ToolSearch.shared.warm(ToolRegistry.families.values.flatMap { $0 })
                try Task.checkCancellation()
            }
            if loadD1 {
                try await D1Engine.shared.load()
                try Task.checkCancellation()
                report(d1: 1)
                BrainEvents.note("d1 loaded")
            }
            system1Ready = loadD1 && loadEmbed
            if loadSystem2 {
                let availableMB = Int(os_proc_available_memory() / 1_000_000)
                BrainEvents.note("loading 8B")
                if availableMB >= Tunables.system2MinAvailableMB {
                    try await System2Engine.shared.load { value in
                        Task { @MainActor in BrainEngine.shared.report(system2: value) }
                    }
                    try Task.checkCancellation()
                    system2Ready = true
                    BrainEvents.note("8B loaded")
                } else {
                    system2SkippedForMemory = true
                    BrainEvents.note("8B skipped for memory")
                }
            }
            progress = 1
            phase = .ready
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error.localizedDescription)
        }
    }
}
