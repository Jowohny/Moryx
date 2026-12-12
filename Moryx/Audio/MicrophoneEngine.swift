import AVFAudio
import Observation

// MARK: - Tunables
nonisolated enum MicTunables {
    /// Requested audio buffer length (seconds). Smaller = less delay between your voice and the sphere.
    static let preferredIOBufferDuration: Double = 0.005
    /// Frames per tap callback (the system may round this).
    static let tapBufferFrames: AVAudioFrameCount = 256
    /// The sphere reacts only while the speech gate is open (exactly when speech-to-text hears you).
    /// While open, its level runs from this many dB below the gate (quiet word endings in the hold)…
    static let levelBelowGateDB: Double = 10
    /// …to this many dB above it (fully loud).
    static let levelAboveGateDB: Double = 10
    /// Speech gate: audio quieter than this (dBFS) reaches speech-to-text as silence, so quieter background
    /// talk isn't transcribed. Your voice near the phone reads about -30 to -10. Adjustable in the debug panel.
    static let speechGateDB: Double = -40
    /// How long the gate stays open after the last loud buffer, so word endings aren't cut off.
    static let speechGateHoldSeconds: Double = 0.3
    /// iOS echo cancellation and noise suppression (needed later so Moryx doesn't hear itself).
    static let voiceProcessingEnabled = true
}

enum MicPermission: Equatable { case undetermined, granted, denied }

/// Where the listening level comes from.
enum LevelSourceKind: String, CaseIterable, Identifiable {
    case microphone, fake
    var id: String { rawValue }
}

/// Owns the audio session and engine. Runs only while the harness is open.
@MainActor
@Observable
final class MicrophoneEngine {
    static let shared = MicrophoneEngine()

    /// Latest level 0...1 for the sphere (read every frame, lock-protected).
    let level = LevelBox()
    private(set) var permission: MicPermission = .undetermined
    private(set) var isRunning = false
    private(set) var lastError: String?
    private(set) var diagnostics = MicDiagnostics()
    private(set) var recordState: RecordState = .idle
    /// The speech gate's level (dBFS), tuned in the debug panel and kept between launches.
    var speechGateDB = UserDefaults.standard.object(forKey: "mic.speechGateDB") as? Double ?? MicTunables.speechGateDB {
        didSet {
            UserDefaults.standard.set(speechGateDB, forKey: "mic.speechGateDB")
            processor.setGate(speechGateDB)
        }
    }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let player = AVAudioPlayerNode()
    @ObservationIgnored private lazy var processor: TapProcessor = {
        let p = TapProcessor(level: level)
        p.setGate(speechGateDB)
        return p
    }()
    @ObservationIgnored private var recording: AVAudioPCMBuffer?
    @ObservationIgnored private var inputFormat: AVAudioFormat?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Set synchronously by requestStart()/stop(). start() re-checks it after every await, so a close
    /// that lands while permission or a restart is pending never leaves the mic on.
    @ObservationIgnored private var wantsRunning = false
    /// True while tearing down and rebuilding for a new microphone; our own deactivation is not a close.
    @ObservationIgnored private var isRestarting = false

    private init() {
        permission = Self.currentPermission()
        let center = NotificationCenter.default
        // iOS 27: the system deactivating our session (a call, Siri, another app) closes Moryx.
        center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let mic = MicrophoneEngine.shared
                guard mic.isRunning, !mic.isRestarting else { return }
                HarnessModel.shared.suspend()
            }
        }
        // Headphones plugged in or removed: rebuild the engine for the new microphone.
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let deviceChange = raw == AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue
                || raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            guard deviceChange else { return }
            MainActor.assumeIsolated { MicrophoneEngine.shared.restartIfRunning() }
        }
        // Sample-rate or hardware changes (e.g. Bluetooth headsets) stop the engine: rebuild it.
        center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            MainActor.assumeIsolated { MicrophoneEngine.shared.restartIfRunning() }
        }
    }

    // MARK: Lifecycle

    /// Opens the microphone (asks for permission the first time).
    func requestStart() {
        wantsRunning = true
        Task { await start() }
    }

    /// Asks for microphone access without starting the engine (setup screen).
    func requestPermission() async {
        let granted = await AVAudioApplication.requestRecordPermission()
        permission = granted ? .granted : .denied
    }

    private func start() async {
        if permission != .granted {
            let granted = await AVAudioApplication.requestRecordPermission()
            permission = granted ? .granted : .denied
        }
        guard permission == .granted, wantsRunning, !isRunning else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setPreferredIOBufferDuration(MicTunables.preferredIOBufferDuration)
            try session.setActive(true)

            let input = engine.inputNode
            if MicTunables.voiceProcessingEnabled {
                try input.setVoiceProcessingEnabled(true)
            }
            processor.reset()
            // nil = the bus's current format, so a hardware sample-rate change can't mismatch the tap.
            input.installTap(onBus: 0, bufferSize: MicTunables.tapBufferFrames, format: nil,
                             block: Self.makeTap(processor))
            if player.engine == nil { engine.attach(player) }
            engine.connect(player, to: engine.mainMixerNode, format: nil)
            engine.prepare()
            try engine.start()
            inputFormat = input.outputFormat(forBus: 0)
            isRunning = true
            lastError = nil
            refreshRoute()
            startPolling()
            LiveTranscriber.shared.start(feed: processor)
        } catch {
            lastError = error.localizedDescription
            teardown()
        }
    }

    /// Retries a start that failed (e.g. iOS refused to record before the app was fully foreground).
    func retryIfNeeded() {
        guard wantsRunning, !isRunning else { return }
        Task { await start() }
    }

    func stop() {
        wantsRunning = false
        guard isRunning else { return }
        teardown()
    }

    private func restartIfRunning() {
        guard isRunning, wantsRunning else { return }
        isRestarting = true
        teardown(deactivateSession: false)
        Task {
            await start()
            isRestarting = false
        }
    }

    private func teardown(deactivateSession: Bool = true) {
        pollTask?.cancel()
        pollTask = nil
        processor.setFeed(nil)
        LiveTranscriber.shared.stop()
        if player.engine != nil { player.stop() }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        _ = processor.endRecording()
        level.write(0)
        isRunning = false
        if case .recording = recordState { recordState = recording == nil ? .idle : .ready }
        if recordState == .playing { recordState = .ready }
    }

    // MARK: Record test (memory only)

    /// Captures `DiagnosticsTunables.recordSeconds` of microphone audio into memory.
    func recordTest() {
        guard isRunning, let format = inputFormat ?? Optional(engine.inputNode.outputFormat(forBus: 0)) else { return }
        let frames = AVAudioFrameCount(DiagnosticsTunables.recordSeconds * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        player.stop()
        recording = nil
        processor.beginRecording(into: buffer)
        recordState = .recording(progress: 0)
    }

    /// Plays the last recording through the speaker.
    func playTest() {
        guard isRunning, engine.isRunning, let buffer = recording, recordState == .ready else { return }
        player.stop()
        engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.makePlaybackDone())
        player.play()
        recordState = .playing
    }

    private func playbackFinished() {
        if recordState == .playing { recordState = .ready }
    }

    // MARK: Diagnostics

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: .seconds(1 / DiagnosticsTunables.diagnosticsRate))
            }
        }
    }

    private func poll() {
        let snap = processor.snapshot()
        diagnostics.dbfs = snap.dbfs
        diagnostics.peakDB = snap.peakDB
        diagnostics.noiseFloorDB = snap.noiseFloorDB
        if case .recording = recordState, let progress = snap.recordProgress {
            if progress >= 1 {
                recording = processor.endRecording()
                recordState = .ready
            } else {
                recordState = .recording(progress: progress)
            }
        }
    }

    private func refreshRoute() {
        let session = AVAudioSession.sharedInstance()
        let port = session.currentRoute.inputs.first
        diagnostics.portName = port?.portName ?? "—"
        diagnostics.portType = port?.portType.rawValue ?? "—"
        diagnostics.sampleRate = session.sampleRate
        diagnostics.ioBufferMs = session.ioBufferDuration * 1000
        diagnostics.voiceProcessing = engine.inputNode.isVoiceProcessingEnabled
    }

    private static func currentPermission() -> MicPermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        default: .undetermined
        }
    }

    // MARK: Real-time helpers (never on the main actor)

    /// Built outside the main actor: the tap runs on a real-time audio thread.
    nonisolated private static func makeTap(_ processor: TapProcessor) -> AVAudioNodeTapBlock {
        { buffer, _ in processor.process(buffer) }
    }

    nonisolated private static func makePlaybackDone() -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in Task { @MainActor in MicrophoneEngine.shared.playbackFinished() } }
    }

    /// dBFS → 0...1 around the speech gate: 0 when the gate is closed.
    nonisolated static func normalized(db: Double, gateDB: Double, gateOpen: Bool) -> Double {
        guard gateOpen else { return 0 }
        let floor = gateDB - MicTunables.levelBelowGateDB
        return min(max((db - floor) / (MicTunables.levelBelowGateDB + MicTunables.levelAboveGateDB), 0), 1)
    }

    /// RMS of the first channel in dBFS.
    nonisolated static func dbfs(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -160 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        return 20 * log10(Double(max(rms, 1e-8)))
    }
}
