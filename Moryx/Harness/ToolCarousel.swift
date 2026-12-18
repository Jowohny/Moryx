import SwiftUI

// MARK: - Tunables
enum ToolCarouselTunables {
    static let rowHeight: CGFloat = 30
    /// Finished steps kept visible above the current one.
    static let pastRows = 1
    /// Upcoming steps visible below the current one.
    static let upcomingRows = 2
    /// Opacity of steps that aren't the current one.
    static let dimOpacity: Double = 0.35
    static let fontSize: CGFloat = 15
    static let iconSize: CGFloat = 15
    static let spinnerLineWidth: CGFloat = 2
    /// Seconds per spinner revolution.
    static let spinnerPeriod: Double = 0.9
    static let failedText = "Couldn't finish"
    static let failedColor = Color(hex: 0xFF8A80)
    /// Spring for the column sliding to the next step.
    static let slideDuration: Double = 0.45
    static let slideBounce: Double = 0.12
}

/// Vertical carousel of Moryx's tool plan: past steps above (dimmed), the current one centred at full
/// opacity, upcoming ones below (dimmed). The whole column slides as one when a step finishes.
struct ToolCarousel: View {
    /// Rows to show: steps with the same words and status (e.g. several "Waiting for your OK") appear once.
    let steps: [ToolStep]

    init(steps: [ToolStep]) { self.steps = Self.collapsed(steps) }

    /// Keeps the first of each words-and-status pair, in order.
    static func collapsed(_ steps: [ToolStep]) -> [ToolStep] {
        var seen = Set<String>()
        return steps.filter { seen.insert("\($0.status.rawValue)|\($0.summary)").inserted }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private typealias T = ToolCarouselTunables

    /// The first step that isn't finished (running, failed, or next up); the last one once all are done.
    /// Never jumps ahead during the gap between one step finishing and the next starting.
    private var currentIndex: Int {
        steps.firstIndex { $0.status != .done } ?? max(steps.count - 1, 0)
    }

    var body: some View {
        let current = currentIndex
        VStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                ToolStepRow(step: step)
                    .frame(height: T.rowHeight)
                    .opacity(opacity(distance: index - current))
                    .transition(.opacity)
            }
        }
        .offset(y: CGFloat(T.pastRows - current) * T.rowHeight)
        .frame(height: T.rowHeight * CGFloat(T.pastRows + 1 + T.upcomingRows), alignment: .top)
        .clipped()
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: .black, location: 0.2),
            .init(color: .black, location: 0.75),
            .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: T.slideDuration, bounce: T.slideBounce),
                   value: steps)
        .allowsHitTesting(false)
    }

    private func opacity(distance: Int) -> Double {
        if distance == 0 { return 1 }
        let visible = distance < 0 ? -distance <= T.pastRows : distance <= T.upcomingRows
        return visible ? T.dimOpacity : 0
    }
}

private struct ToolStepRow: View {
    let step: ToolStep
    private typealias T = ToolCarouselTunables

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: T.iconSize, height: T.iconSize)
                .id(step.status) // swap icons with a transition (arc closes into ✓)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            Text(step.status == .failed ? T.failedText : step.summary)
                .font(.system(size: T.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var icon: some View {
        switch step.status {
        case .running:
            Spinner()
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: T.iconSize - 2, weight: .semibold))
                .foregroundStyle(Palette.glacier)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: T.iconSize - 2, weight: .semibold))
                .foregroundStyle(T.failedColor)
        case .upcoming:
            Circle()
                .fill(.white.opacity(0.7))
                .frame(width: 5, height: 5)
        }
    }
}

/// Thin amber arc that rotates while a tool runs.
private struct Spinner: View {
    @State private var spinning = false
    private typealias T = ToolCarouselTunables

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(Palette.amber, style: StrokeStyle(lineWidth: T.spinnerLineWidth, lineCap: .round))
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: T.spinnerPeriod).repeatForever(autoreverses: false)) {
                    spinning = true
                }
            }
    }
}
