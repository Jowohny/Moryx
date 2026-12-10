import QuartzCore

// MARK: - Tunables
private enum Tunables {
    /// The display rate the sphere asks for; a gap longer than one of these is a dropped frame.
    static let targetHz: Double = 120
}

nonisolated struct FrameReport: Codable, Sendable {
    let frames: Int
    /// 95th-percentile time between frames.
    let p95Ms: Double
    /// Share of 120 Hz frames that never got drawn.
    let droppedPercent: Double
}

/// Records how evenly the sphere's frames arrive. `FrameClock` feeds it every display tick.
@MainActor
final class FrameStats {
    static let shared = FrameStats()

    private var recording = false
    private var last: CFTimeInterval?
    private var deltas: [Double] = []

    func begin() {
        deltas = []
        last = nil
        recording = true
    }

    func tick(_ timestamp: CFTimeInterval) {
        guard recording else { return }
        if let last { deltas.append(timestamp - last) }
        last = timestamp
    }

    func end() -> FrameReport {
        recording = false
        guard !deltas.isEmpty else { return FrameReport(frames: 0, p95Ms: 0, droppedPercent: 0) }
        let sorted = deltas.sorted()
        let p95 = sorted[min(Int(Double(sorted.count) * 0.95), sorted.count - 1)]
        let hz = Tunables.targetHz
        let dropped = deltas.reduce(0) { $0 + max(($1 * hz).rounded() - 1, 0) }
        let expected = max((deltas.reduce(0, +) * hz).rounded(), 1)
        return FrameReport(frames: deltas.count + 1, p95Ms: p95 * 1000, droppedPercent: dropped / expected * 100)
    }
}
