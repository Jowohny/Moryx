import os

/// The latest voice level (0...1), written on the audio thread and read by the sphere every frame.
/// A lock instead of SwiftUI observation keeps 120 Hz updates from re-rendering views.
nonisolated final class LevelBox: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: 0.0)

    func write(_ newValue: Double) { value.withLock { $0 = newValue } }
    func read() -> Double { value.withLock { $0 } }
}
