import AVFAudio
import os

// MARK: - Tunables
nonisolated enum DiagnosticsTunables {
    /// How often the debug panel numbers refresh (Hz).
    static let diagnosticsRate: Double = 15
    /// How long the peak marker holds before falling.
    static let peakHoldSeconds: Double = 1.5
    /// How fast the noise-floor estimate creeps up when the room gets louder (dB per second).
    /// It drops instantly when the room gets quieter.
    static let noiseFloorRiseDBPerSecond: Double = 1.5
    /// Length of the record-and-play-back test.
    static let recordSeconds: Double = 5
}

/// A snapshot of how the microphone is doing, shown in the debug panel.
struct MicDiagnostics: Equatable {
    var dbfs: Double = -160
    var peakDB: Double = -160
    var noiseFloorDB: Double = -160
    var portName = "—"
    var portType = "—"
    var sampleRate: Double = 0
    var ioBufferMs: Double = 0
    var voiceProcessing = false
}

enum RecordState: Equatable {
    case idle
    case recording(progress: Double)
    case ready
    case playing
}

/// Everything the real-time audio thread touches, behind one lock.
/// The tap calls `process`; the main actor polls `snapshot` and drives recording.
/// A copied mic buffer handed from the audio thread to the transcriber (owned by one side at a time).
nonisolated struct PCMChunk: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

nonisolated final class TapProcessor: @unchecked Sendable {
    private struct State {
        var dbfs: Double = -160
        var peakDB: Double = -160
        var peakAge: Double = 0
        var noiseFloorDB: Double = 0
        var hasFloor = false
        var recording: AVAudioPCMBuffer?
        var gateDB = MicTunables.speechGateDB
        var gateOpenFor: Double = 0
    }

    let level: LevelBox
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// Where mic audio goes for speech-to-text (nil = nobody listening).
    private let feed = OSAllocatedUnfairLock<AsyncStream<PCMChunk>.Continuation?>(initialState: nil)

    init(level: LevelBox) { self.level = level }

    func setFeed(_ continuation: AsyncStream<PCMChunk>.Continuation?) {
        feed.withLock { old in old?.finish(); old = continuation }
    }

    func setGate(_ db: Double) {
        state.withLockUnchecked { $0.gateDB = db }
    }

    /// Called on the audio thread for every buffer.
    func process(_ buffer: AVAudioPCMBuffer) {
        let db = MicrophoneEngine.dbfs(of: buffer)
        let dt = Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
        // Speech gate: below the gate level (after a short hold) the transcriber hears silence, keeping its timing.
        let (open, gateDB) = state.withLockUnchecked { s -> (Bool, Double) in
            s.gateOpenFor = db >= s.gateDB ? MicTunables.speechGateHoldSeconds : s.gateOpenFor - dt
            return (s.gateOpenFor > 0, s.gateDB)
        }
        // ponytail: copies (allocates) on the audio thread; move to a preallocated ring buffer if it glitches.
        if let continuation = feed.withLock({ $0 }), let copy = Self.copy(buffer, silent: !open) {
            continuation.yield(PCMChunk(buffer: copy))
        }
        level.write(MicrophoneEngine.normalized(db: db, gateDB: gateDB, gateOpen: open))

        state.withLockUnchecked { s in
            s.dbfs = db
            s.peakAge += dt
            if db >= s.peakDB || s.peakAge > DiagnosticsTunables.peakHoldSeconds {
                s.peakDB = db
                s.peakAge = 0
            }
            if !s.hasFloor || db < s.noiseFloorDB {
                s.noiseFloorDB = db
                s.hasFloor = true
            } else {
                s.noiseFloorDB += DiagnosticsTunables.noiseFloorRiseDBPerSecond * dt
            }
            if let rec = s.recording, rec.frameLength < rec.frameCapacity {
                Self.append(buffer, to: rec)
            }
        }
    }

    /// The tap reuses its buffer, so the transcriber gets its own copy (zeros when the gate is closed).
    private static func copy(_ buffer: AVAudioPCMBuffer, silent: Bool = false) -> AVAudioPCMBuffer? {
        guard let out = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        out.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount), frames = Int(buffer.frameLength)
        guard let src = buffer.floatChannelData, let dst = out.floatChannelData else { return nil }
        for c in 0..<(buffer.format.isInterleaved ? 1 : channels) {
            let count = frames * (buffer.format.isInterleaved ? channels : 1)
            if silent { dst[c].update(repeating: 0, count: count) } else { dst[c].update(from: src[c], count: count) }
        }
        return out
    }

    func snapshot() -> (dbfs: Double, peakDB: Double, noiseFloorDB: Double, recordProgress: Double?) {
        state.withLockUnchecked { s in
            let progress = s.recording.map { Double($0.frameLength) / Double(max($0.frameCapacity, 1)) }
            return (s.dbfs, s.peakDB, s.noiseFloorDB, progress)
        }
    }

    func beginRecording(into buffer: AVAudioPCMBuffer) {
        state.withLockUnchecked { $0.recording = buffer }
    }

    /// Stops recording and hands back whatever was captured.
    func endRecording() -> AVAudioPCMBuffer? {
        state.withLockUnchecked { s in
            defer { s.recording = nil }
            return s.recording
        }
    }

    func reset() {
        state.withLockUnchecked { $0 = State(recording: nil, gateDB: $0.gateDB) }
    }

    private static func append(_ source: AVAudioPCMBuffer, to dest: AVAudioPCMBuffer) {
        guard let src = source.floatChannelData, let dst = dest.floatChannelData else { return }
        let room = Int(dest.frameCapacity - dest.frameLength)
        let count = min(Int(source.frameLength), room)
        let channels = min(Int(source.format.channelCount), Int(dest.format.channelCount))
        let offset = Int(dest.frameLength)
        for ch in 0..<channels {
            (dst[ch] + offset).update(from: src[ch], count: count)
        }
        dest.frameLength += AVAudioFrameCount(count)
    }
}
