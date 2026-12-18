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
    // Mute button: top-right corner, level with the Dynamic Island (the status bar is hidden while open), on its
    // own layer so it takes no room from the layout
    static let muteSize: CGFloat = 54
    static let muteTrailingPadding: CGFloat = 25
    static let muteOpacity: Double = 0.7
    /// Gap (pt) between the text box and the bottom of the safe area (just above the home bar).
    static let fieldBottomPadding: CGFloat = 8
    // Text box (type instead of speak), at the bottom; rides above the keyboard when focused
    static let fieldPlaceholder = "Type to Moryx…"
    static let fieldHeight: CGFloat = 36
    /// The field grows with what you type up to this many lines, then scrolls.
    static let fieldMaxLines = 8
    /// Top/bottom padding (pt) around the text inside the field.
    static let fieldVerticalPadding: CGFloat = 12
    /// Height of the field with one line of text: never less than `fieldHeight`.
    static var fieldOneLineHeight: CGFloat {
        max(fieldHeight, UIFont.preferredFont(forTextStyle: .subheadline).lineHeight + 2 * fieldVerticalPadding)
    }
    static let fieldCornerRadius: CGFloat = 24
    static let fieldHorizontalPadding: CGFloat = 14
    static let fieldBackgroundOpacity: Double = 0.1
    static let fieldSendSize: CGFloat = 28
    /// Gap (pt) between the focused field and the keyboard.
    static let fieldKeyboardGap: CGFloat = 8
    /// Swipe distance (pt) that hides the cards (down on them) or brings them back (up anywhere).
    static let cardsSwipeDistance: CGFloat = 60
    /// Swipes starting this close (pt) to the bottom edge are left to iOS (home gesture).
    static let homeEdgeExclusion: CGFloat = 60
    /// "Show cards" pill above the text box while cards are hidden.
    static let showCardsPillHeight: CGFloat = 28
    static let showCardsGap: CGFloat = 8
    /// Gap (pt) between the bottom of the cards (or their page dots) and the text box.
    static let cardsGapAboveField: CGFloat = 8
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

/// Where things stack under the sphere: shared by the screen and the card-height fit.
enum HarnessLayout {
    /// Home bar (34) + the text box and its gaps: cards stop above this.
    static var bottomReserve: CGFloat { 34 + Tunables.fieldBottomPadding + Tunables.fieldOneLineHeight
        + Tunables.cardsGapAboveField }

    /// Caption top: just under the sphere at its loudest, so the voice swell never covers the words.
    static func captionTop(sphere: (center: CGPoint, radius: CGFloat)) -> CGFloat {
        sphere.center.y + sphere.radius * SphereTunables.voiceReach + CaptionTunables.gapBelowSphere
    }

    /// Tool steps sit right under the caption's measured height (0 = no caption), capped at its line limit.
    static func stepsTop(captionTop: CGFloat, captionHeight: CGFloat, compact: Bool) -> CGFloat {
        guard captionHeight > 0 else { return captionTop }
        let lines = compact ? CaptionTunables.compactMaxLines : CaptionTunables.maxLines
        return captionTop + min(captionHeight, CGFloat(lines) * CaptionTunables.lineHeight)
            + CardCarouselTunables.gapBelowSteps
    }

    /// Top of the card carousel (cards showing, so the caption is capped at its compact line count).
    static func cardsTop(sphere: (center: CGPoint, radius: CGFloat), captionHeight: CGFloat) -> CGFloat {
        let stepsTop = stepsTop(captionTop: captionTop(sphere: sphere), captionHeight: captionHeight, compact: true)
        let stepRows = CGFloat(ToolCarouselTunables.pastRows + 1 + ToolCarouselTunables.upcomingRows)
        return stepsTop + ToolCarouselTunables.rowHeight * stepRows + CardCarouselTunables.gapBelowSteps
    }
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
    @State private var runner = TurnRunner.shared
    @State private var typed = ""
    /// Measured height of the caption, so the tool steps sit right under it.
    @State private var captionHeight: CGFloat = 0
    @FocusState private var fieldFocused: Bool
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
                    let sphere = SphereTunables.layout(in: proxy.size, compact: model.showsCards ? 1 : 0,
                                                       typing: model.isTyping ? 1 : 0)
                    let captionTop = HarnessLayout.captionTop(sphere: sphere)
                    let shownCaptionHeight = model.caption == nil ? 0 : captionHeight
                    let stepsTop = HarnessLayout.stepsTop(captionTop: captionTop, captionHeight: shownCaptionHeight,
                                                          compact: model.showsCards)
                    if model.phase == .active, let caption = model.caption {
                        CaptionView(caption: caption, state: model.state, compact: model.showsCards)
                            .frame(width: proxy.size.width)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { captionHeight = $0 }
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
                    if model.phase == .active && model.showsCards {
                        let cardsTop = HarnessLayout.cardsTop(sphere: sphere, captionHeight: shownCaptionHeight)
                        CardCarousel(cards: model.cards, width: proxy.size.width,
                                     height: CardCarouselTunables.fittedHeight(
                                        top: cardsTop, screenHeight: proxy.size.height, multiple: model.cards.count > 1))
                            .offset(y: cardsTop)
                            // Swipe down on the cards: hide them, sphere back to full size.
                            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { drag in
                                let t = drag.translation
                                if t.height > Tunables.cardsSwipeDistance && t.height > abs(t.width) {
                                    model.cardsHidden = true
                                }
                            })
                            .transition(.opacity.combined(with: .offset(y: 24)))
                    }
                }
                .animation(.easeOut(duration: 0.3), value: brain.phase == .loading)
                .animation(.easeOut(duration: 0.25), value: model.toolSteps.isEmpty)
                .animation(.easeOut(duration: 0.25), value: model.caption == nil)
                // Same pace as the sphere's own per-frame layout blend.
                .animation(.smooth(duration: 0.6), value: model.showsCards)
                .animation(.smooth(duration: 0.6), value: model.isTyping)
                // Steps slide down smoothly as the reply adds caption lines.
                .animation(.easeOut(duration: 0.2), value: captionHeight)
                .ignoresSafeArea()
            }

            IslandPill(phase: model.phase, entranceStart: model.phaseChangedAt)

            if model.phase == .active {
                VStack(spacing: Tunables.showCardsGap) {
                    if model.cardsHidden && !model.cards.isEmpty { showCardsPill.transition(.opacity) }
                    if brain.phase == .ready { textBox }
                }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, fieldFocused ? Tunables.fieldKeyboardGap : Tunables.fieldBottomPadding)
                    .transition(.opacity)
                muteButton
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, IslandTunables.islandTopOffset
                             + (IslandTunables.islandHeight - Tunables.muteSize) / 2)
                    .padding(Tunables.muteTrailingPadding)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }

            if let r = gate.overlay { gateOverlay(r).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.3), value: gate.overlay == nil)
        .animation(.easeInOut(duration: 0.4), value: model.phase == .resting)
        .animation(.smooth(duration: 0.4), value: model.cardsHidden)
        // Swipe up anywhere (not from the home-bar edge) brings hidden cards back.
        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { drag in
            let t = drag.translation
            guard model.cardsHidden, !model.cards.isEmpty, -t.height > Tunables.cardsSwipeDistance,
                  -t.height > abs(t.width),
                  drag.startLocation.y < UIScreen.main.bounds.height - Tunables.homeEdgeExclusion else { return }
            model.cardsHidden = false
        })
        .onChange(of: fieldFocused) { _, focused in model.isTyping = focused }
        .onChange(of: model.isTyping) { _, typing in if !typing { fieldFocused = false } }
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
        .onTapGesture { model.screenTapped() }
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

    /// Type instead of speak: Return or the arrow sends it as your turn; the text stays if Moryx is still answering.
    /// Brings swiped-away cards back (tap, or swipe up anywhere).
    private var showCardsPill: some View {
        Button { model.cardsHidden = false } label: {
            Label(model.cards.count == 1 ? "Show card" : "Show \(model.cards.count) cards", systemImage: "chevron.up")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .frame(height: Tunables.showCardsPillHeight)
                .background(Capsule().fill(.white.opacity(Tunables.fieldBackgroundOpacity)))
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    /// Mic on/off, icon only. Muted keeps the mic off so nothing you or the room say interrupts a reply.
    private var muteButton: some View {
        Button { model.micMuted.toggle() } label: {
            Image(systemName: model.micMuted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 15, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Tunables.muteSize, height: Tunables.muteSize)
                .background(Circle().fill(.white.opacity(Tunables.fieldBackgroundOpacity)))
                .foregroundStyle(.white)
        }
        .opacity(Tunables.muteOpacity)
        .accessibilityLabel(model.micMuted ? "Unmute microphone" : "Mute microphone")
    }

    private var textBox: some View {
        let canSend = !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !runner.isRunning
        return HStack(alignment: .center, spacing: 6) {
            TextField(Tunables.fieldPlaceholder, text: $typed, axis: .vertical)
                .lineLimit(1...Tunables.fieldMaxLines)
                .focused($fieldFocused)
                .submitLabel(.send)
                .font(.subheadline)
                .padding(.vertical, Tunables.fieldVerticalPadding)
                .onChange(of: typed) { _, text in
                    let kept = model.typedChanged(text)
                    guard kept != text else { return }
                    typed = kept
                    if kept.isEmpty { fieldFocused = false }
                }
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: Tunables.fieldSendSize, height: Tunables.fieldSendSize)
                    .background(Circle().fill(canSend ? Color.accentColor : .white.opacity(0.15)))
                    .foregroundStyle(.white)
            }
            .disabled(!canSend)
        }
        .padding(.leading, Tunables.fieldHorizontalPadding)
        // Same gap right of the send button as above and below it on one line.
        .padding(.trailing, (Tunables.fieldOneLineHeight - Tunables.fieldSendSize) / 2)
        .frame(minHeight: Tunables.fieldHeight)
        .background(RoundedRectangle(cornerRadius: Tunables.fieldCornerRadius)
            .fill(.white.opacity(Tunables.fieldBackgroundOpacity)))
        .padding(.horizontal, Tunables.fieldHorizontalPadding)
    }

    private func send() {
        guard model.sendTyped(typed) else { return }
        typed = ""
        fieldFocused = false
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
