import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// Opacity of the faint glow under the Dynamic Island while Moryx is resting.
    static let restingGlowOpacity: Double = 0.18
    /// Radius (pt) of the resting glow.
    static let restingGlowRadius: CGFloat = 60
    /// Distance (pt) from the top of the screen to the centre of the resting glow.
    static let restingGlowYOffset: CGFloat = 70
    /// Hold this long (seconds) anywhere on screen to open the debug panel.
    static let debugLongPressDuration: Double = 0.6
}

/// Root screen of the app.
struct HarnessView: View {
    @State private var model = HarnessModel.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDebug = false

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()

            if model.phase == .resting {
                restingGlow
                    .transition(.opacity)
            } else {
                GeometryReader { proxy in
                    SphereView(
                        model: model,
                        islandPoint: CGPoint(
                            x: proxy.size.width / 2,
                            y: IslandTunables.islandTopOffset + IslandTunables.islandHeight / 2
                        ),
                        levelSource: currentLevel
                    )
                }
                .ignoresSafeArea()
            }

            IslandPill(phase: model.phase, state: model.state)
        }
        .animation(.easeInOut(duration: 0.4), value: model.phase == .resting)
        // Finish the open/close once its animation has had time to play.
        .task(id: model.phaseChangedAt) {
            guard model.phase == .entering || model.phase == .exiting else { return }
            try? await Task.sleep(for: .seconds(model.remainingTransitionTime))
            guard !Task.isCancelled else { return }
            model.finishTransition()
        }
        // Leaving the app closes Moryx instantly so the mic never runs in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.snapToResting() }
            // A cold launch from the Action button can try the mic before iOS allows recording.
            if phase == .active { MicrophoneEngine.shared.retryIfNeeded() }
        }
        .contentShape(Rectangle())
        // Hidden debug panel for testing states and the microphone.
        .onLongPressGesture(minimumDuration: Tunables.debugLongPressDuration) { showDebug = true }
        .sheet(isPresented: $showDebug) {
            DebugPanel(model: model, mic: MicrophoneEngine.shared)
        }
        .statusBarHidden(model.phase != .resting)
        .persistentSystemOverlays(model.phase == .resting ? .automatic : .hidden)
    }

    /// Raw voice level for the sphere, read once per frame.
    private func currentLevel() -> Double {
        let t = Date.timeIntervalSinceReferenceDate
        if model.state == .speaking { return FakeVoiceSignal.speaking(t: t) }
        switch model.levelSource {
        case .microphone: return MicrophoneEngine.shared.level.read()
        case .fake: return FakeVoiceSignal.listening(t: t)
        }
    }

    private var restingGlow: some View {
        GeometryReader { proxy in
            RadialGradient(
                colors: [Palette.glacier.opacity(Tunables.restingGlowOpacity), .clear],
                center: UnitPoint(x: 0.5, y: Tunables.restingGlowYOffset / max(proxy.size.height, 1)),
                startRadius: 0,
                endRadius: Tunables.restingGlowRadius
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

#Preview {
    HarnessView()
}
