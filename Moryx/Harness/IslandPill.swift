import SwiftUI

// MARK: - Tunables
/// Size and position of the drawn pill that sits exactly on top of the hardware Dynamic Island.
/// Calibrate against a device screenshot if it doesn't line up perfectly.
enum IslandTunables {
    static let islandWidth: CGFloat = 126
    static let islandHeight: CGFloat = 37
    /// Distance from the top of the screen to the top of the island.
    static let islandTopOffset: CGFloat = 11
    /// How much the island grows when the Action button is pressed.
    static let popScale: CGFloat = 1.2
    /// Reopening while a close is this close to done (exit progress left) counts as a fresh open, with the pop.
    static let freshOpenThreshold: Double = 0.1
}

/// A black capsule drawn over the hardware Dynamic Island that pops when Moryx opens.
/// Tool calls show under the sphere (ToolCarousel) until the real Live Activity exists.
struct IslandPill: View {
    let phase: HarnessPhase
    /// Changes whenever an entrance (re)starts, so the pop plays when Moryx is actually visible.
    let entranceStart: Date

    @State private var popTrigger = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule()
            .fill(.black)
            .frame(width: IslandTunables.islandWidth, height: IslandTunables.islandHeight)
            .keyframeAnimator(initialValue: CGFloat(1), trigger: popTrigger) { content, scale in
                content.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(IslandTunables.popScale, duration: HarnessTimings.popDuration, spring: .snappy)
                SpringKeyframe(1, duration: 0.35, spring: .bouncy)
            }
            .onChange(of: entranceStart) {
                if phase == .entering && !reduceMotion { popTrigger += 1 }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, IslandTunables.islandTopOffset)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
