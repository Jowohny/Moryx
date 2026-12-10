import QuartzCore
import Observation

// MARK: - Tunables
private enum Tunables {
    /// Frame rate the sphere asks the display for (ProMotion maximum is 120).
    static let preferredFrameRate: Float = 120
    /// Lowest rate iOS may drop to (e.g. when the phone is hot) before we'd rather stutter.
    static let minimumFrameRate: Float = 80
}

/// Ticks once per display refresh and asks iOS for ProMotion's full 120 Hz.
/// SwiftUI's `TimelineView(.animation)` can't request a frame rate, and iOS may hold it at 60.
@MainActor
@Observable
final class FrameClock: NSObject {
    /// Time of the latest frame. Reading it in a view body redraws that view every frame.
    private(set) var now = Date()

    @ObservationIgnored private var link: CADisplayLink?

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: Tunables.minimumFrameRate,
            maximum: Tunables.preferredFrameRate,
            preferred: Tunables.preferredFrameRate
        )
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        now = Date()
        FrameStats.shared.tick(link.timestamp)
    }
}
