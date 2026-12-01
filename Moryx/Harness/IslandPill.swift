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
    /// Width of the island while a tool is running.
    static let toolWidth: CGFloat = 258
    /// Placeholder label until real tool calls exist.
    static let toolLabel = "Reading your calendar"
    static let toolLabelSize: CGFloat = 13
    static let toolGlyphSize: CGFloat = 18
    static let toolHorizontalPadding: CGFloat = 14
    /// Springiness of the width change (lower = bouncier).
    static let stretchDampingFraction: Double = 0.72
    static let stretchResponse: Double = 0.45
}

/// A black capsule drawn over the hardware Dynamic Island. It pops on open and stretches to show the
/// current tool call. (The real Live Activity comes in Part 2.)
struct IslandPill: View {
    let phase: HarnessPhase
    let state: HarnessState
    /// Changes whenever an entrance (re)starts, so the pop plays when Moryx is actually visible.
    let entranceStart: Date

    @State private var popTrigger = 0

    private var showsTool: Bool { phase == .active && state == .tool }

    var body: some View {
        HStack(spacing: 10) {
            if showsTool {
                Circle()
                    .fill(RadialGradient(colors: [.white, Palette.amber, .clear],
                                         center: UnitPoint(x: 0.35, y: 0.35),
                                         startRadius: 0, endRadius: IslandTunables.toolGlyphSize * 0.6))
                    .frame(width: IslandTunables.toolGlyphSize, height: IslandTunables.toolGlyphSize)
                Text(IslandTunables.toolLabel)
                    .font(.system(size: IslandTunables.toolLabelSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
                ProgressView()
                    .controlSize(.mini)
                    .tint(.white)
            }
        }
        .padding(.horizontal, IslandTunables.toolHorizontalPadding)
        .frame(width: showsTool ? IslandTunables.toolWidth : IslandTunables.islandWidth,
               height: IslandTunables.islandHeight)
        .background(Capsule().fill(.black))
        .clipShape(Capsule())
        .keyframeAnimator(initialValue: CGFloat(1), trigger: popTrigger) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            SpringKeyframe(IslandTunables.popScale, duration: HarnessTimings.popDuration, spring: .snappy)
            SpringKeyframe(1, duration: 0.35, spring: .bouncy)
        }
        .animation(.spring(response: IslandTunables.stretchResponse,
                           dampingFraction: IslandTunables.stretchDampingFraction), value: showsTool)
        .onChange(of: entranceStart) {
            if phase == .entering { popTrigger += 1 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, IslandTunables.islandTopOffset)
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
