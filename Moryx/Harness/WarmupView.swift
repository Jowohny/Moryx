import SwiftUI

// MARK: - Tunables
enum WarmupTunables {
    static let text = "Warming up the brain…"
    static let barWidth: CGFloat = 120
    static let barHeight: CGFloat = 2
    static let barTrackOpacity: Double = 0.15
    static let gap: CGFloat = 10
    /// How the bar follows the loading progress (it arrives in bursts, so a long, soft ease).
    static let barAnimation = Animation.easeInOut(duration: 0.9)
}

/// Under the sphere while the models load: a line of text and a thin progress bar.
struct WarmupView: View {
    let progress: Double
    private typealias T = WarmupTunables

    var body: some View {
        VStack(spacing: T.gap) {
            Text(T.text)
                .font(.system(size: StatusLineTunables.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(StatusLineTunables.textOpacity))
            Capsule()
                .fill(.white.opacity(T.barTrackOpacity))
                .frame(width: T.barWidth, height: T.barHeight)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Palette.glacier)
                        .frame(width: T.barWidth * min(max(progress, 0), 1), height: T.barHeight)
                        .animation(T.barAnimation, value: progress)
                }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(T.text)
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}
