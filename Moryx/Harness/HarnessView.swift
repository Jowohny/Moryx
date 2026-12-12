import SwiftUI

// MARK: - Tunables
private enum Tunables {
    // Swipe-up hint shown after Moryx closes
    static let hintText = "Swipe up to go home"
    static let hintOpacity: Double = 0.5
    static let hintFontSize: CGFloat = 15
    static let hintChevronSize: CGFloat = 22
    /// Gap (pt) between the hint and the bottom of the safe area (just above the home bar).
    static let hintBottomPadding: CGFloat = 16
    // Mute toggle at the bottom of the open screen
    static let muteBottomPadding: CGFloat = 8
    static let muteOpacity: Double = 0.6
    /// Wait after the collapse before the hint fades in, and how long the fade takes.
    static let hintFadeInDelay: Double = 0.3
    static let hintFadeInDuration: Double = 0.4
    /// How far (pt) the chevron drifts up, how long that takes, and the pause between nudges.
    static let hintNudgeDistance: CGFloat = 6
    static let hintNudgeDuration: Double = 0.5
    static let hintNudgePause: Double = 2.5
    /// Hold this long (seconds) anywhere on screen to open the debug panel.
    static let debugLongPressDuration: Double = 0.6
}

/// Root screen of the app.
struct HarnessView: View {
    @State private var model = HarnessModel.shared
    @State private var brain = BrainEngine.shared
    @State private var gate = GateRun.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDebug = false
    @State private var showHint = false
    @AppStorage(SetupView.completedKey) private var hasCompletedSetup = false

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()

            if model.phase == .resting {
                if showHint {
                    swipeHint
                        // Fades in once Moryx is confirmed off; disappears instantly when it reopens.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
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
                    let sphere = SphereTunables.layout(in: proxy.size, compact: model.cards.isEmpty ? 0 : 1)
                    let captionTop = sphere.center.y + sphere.radius + ToolCarouselTunables.gapBelowSphere + CaptionTunables.gapBelowSphere
                    let captionLines = model.cards.isEmpty ? CaptionTunables.maxLines : CaptionTunables.compactMaxLines
                    let stepsTop = captionTop + (model.caption == nil ? 0
                        : CGFloat(captionLines) * CaptionTunables.lineHeight + CardCarouselTunables.gapBelowSteps)
                    if model.phase == .active, let caption = model.caption {
                        CaptionView(caption: caption, state: model.state, compact: !model.cards.isEmpty)
                            .frame(width: proxy.size.width)
                            .offset(y: captionTop)
                            .transition(.opacity)
                    }
                    if model.phase == .active && brain.phase == .loading {
                        WarmupView(progress: brain.progress)
                            .frame(width: proxy.size.width)
                            .offset(y: captionTop)
                            .transition(.opacity)
                    }
                    if model.phase == .active && brain.phase != .loading
                        && model.caption == nil && model.toolSteps.isEmpty {
                        StatusLine(mic: MicrophoneEngine.shared, transcriber: LiveTranscriber.shared)
                            .frame(width: proxy.size.width)
                            .offset(y: captionTop)
                    }
                    if model.phase == .active && !model.toolSteps.isEmpty {
                        ToolCarousel(steps: model.toolSteps)
                            .frame(width: proxy.size.width)
                            .offset(y: stepsTop)
                            .transition(.opacity)
                    }
                    if model.phase == .active && !model.cards.isEmpty {
                        CardCarousel(cards: model.cards, width: proxy.size.width)
                            .offset(y: stepsTop + ToolCarouselTunables.rowHeight
                                    * CGFloat(ToolCarouselTunables.pastRows + 1 + ToolCarouselTunables.upcomingRows)
                                    + CardCarouselTunables.gapBelowSteps)
                            .transition(.opacity.combined(with: .offset(y: 24)))
                    }
                }
                .animation(.easeOut(duration: 0.3), value: brain.phase == .loading)
                .animation(.easeOut(duration: 0.25), value: model.toolSteps.isEmpty)
                .animation(.easeOut(duration: 0.25), value: model.caption == nil)
                // Same pace as the sphere's own per-frame layout blend.
                .animation(.smooth(duration: 0.6), value: model.cards.isEmpty)
                .ignoresSafeArea()
            }

            IslandPill(phase: model.phase, entranceStart: model.phaseChangedAt)

            if model.phase == .active {
                Toggle(isOn: $model.micMuted) {
                    Label(model.micMuted ? "Muted" : "Mic on", systemImage: model.micMuted ? "mic.slash" : "mic")
                        .font(.footnote)
                }
                .fixedSize()
                .opacity(Tunables.muteOpacity)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, Tunables.muteBottomPadding)
                .transition(.opacity)
            }

            if let r = gate.overlay { gateOverlay(r).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.3), value: gate.overlay == nil)
        .animation(.easeInOut(duration: 0.4), value: model.phase == .resting)
        // Finish the open/close once its animation has had time to play.
        .task(id: model.phaseChangedAt) {
            guard model.phase == .entering || model.phase == .exiting else { return }
            try? await Task.sleep(for: .seconds(model.remainingTransitionTime))
            guard !Task.isCancelled else { return }
            model.finishTransition()
        }
        // Leaving the app closes Moryx instantly so the mic never runs in the background; the models stay
        // loaded for a short grace period (a quick app switch keeps them), then unload.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.suspend()
                brain.enteredBackground()
            }
            // A cold launch from the Action button can try the mic before iOS allows recording.
            if phase == .active {
                brain.enteredForeground()
                model.didEnterForeground()
                model.resumeIfOn()
                model.restartEntranceIfLaunching()
                MicrophoneEngine.shared.retryIfNeeded()
            }
        }
        // The mic waits for the warm-up to finish.
        .onChange(of: brain.phase) { _, phase in
            if phase == .ready { model.startMicIfBrainReady() }
        }
        // Low on memory while in the background: free the models; they reload with the warm-up on return.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            BrainEvents.note("memory warning (\(scenePhase == .background ? "background" : "foreground"))")
            if scenePhase == .background { brain.memoryWarningInBackground() }
        }
        // Cold launch: Moryx comes back on if it was left on.
        .onAppear {
            model.didEnterForeground()
            model.resumeIfOn()
        }
        // The hint shows only once Moryx is confirmed off: closed, not left on, and not just
        // arrived (an Action-button press may still be on its way).
        .task(id: model.phase == .resting && !model.isOn && scenePhase == .active) {
            guard model.phase == .resting, !model.isOn, scenePhase == .active else {
                showHint = false
                return
            }
            let settle = HarnessTimings.foregroundSettle - Date.now.timeIntervalSince(model.lastForegroundAt)
            try? await Task.sleep(for: .seconds(max(Tunables.hintFadeInDelay, settle)))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: Tunables.hintFadeInDuration)) { showHint = true }
        }
        .contentShape(Rectangle())
        // Tap anywhere to send what you've said without waiting for the pause.
        .onTapGesture { if model.phase == .active { LiveTranscriber.shared.sendNow() } }
        // Hidden debug panel for testing states and the microphone.
        .onLongPressGesture(minimumDuration: Tunables.debugLongPressDuration) { showDebug = true }
        .sheet(isPresented: $showDebug) {
            DebugPanel(model: model, mic: MicrophoneEngine.shared)
        }
        .fullScreenCover(isPresented: .constant(!hasCompletedSetup)) {
            SetupView { hasCompletedSetup = true }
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

    /// Shown for a few seconds after a gate run (the debug panel is closed while it runs).
    private func gateOverlay(_ r: GateResult) -> some View {
        Text(String(format: "Gate %@ · p95 %.1f ms · %.1f tok/s", r.passed ? "PASS" : "FAIL", r.frame.p95Ms,
                    r.tokensPerSecond))
            .font(.footnote.monospacedDigit().weight(.medium))
            .foregroundStyle(r.passed ? .green : .red)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, Tunables.hintBottomPadding)
            .allowsHitTesting(false)
    }

    private var swipeHint: some View {
        VStack(spacing: 6) {
            Image(systemName: "chevron.compact.up")
                .font(.system(size: Tunables.hintChevronSize, weight: .medium))
                .keyframeAnimator(initialValue: CGFloat(0), repeating: !reduceMotion) { content, y in
                    content.offset(y: y)
                } keyframes: { _ in
                    CubicKeyframe(-Tunables.hintNudgeDistance, duration: Tunables.hintNudgeDuration)
                    CubicKeyframe(0, duration: Tunables.hintNudgeDuration)
                    LinearKeyframe(0, duration: Tunables.hintNudgePause)
                }
            Text(Tunables.hintText)
                .font(.system(size: Tunables.hintFontSize, weight: .medium))
        }
        .foregroundStyle(.white.opacity(Tunables.hintOpacity))
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, Tunables.hintBottomPadding)
        .allowsHitTesting(false)
    }
}

#Preview {
    HarnessView()
}
