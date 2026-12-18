import Foundation
import Observation
import UIKit

// MARK: - Tunables
/// Timing of the open/close choreography (seconds).
enum HarnessTimings {
    /// The island pops before the dots start pouring out.
    static let popDuration: Double = 0.18
    /// After a launch from another app, wait this long once Moryx is on screen before starting,
    /// so the entrance isn't hidden behind iOS's own app-opening animation.
    static let launchSettleDelay: Double = 0.1
    /// After the app comes forward, an Action-button press within this window opens (never closes) Moryx,
    /// and the swipe-up hint waits this long so it can't flash before Moryx resumes.
    static let foregroundSettle: Double = 1.2
    /// Dots pouring out of the island into the sphere.
    static let entranceDuration: Double = 1.1
    /// Dots collapsing back into the island.
    static let exitDuration: Double = 0.65
    /// With Reduce Motion on, opening and closing is a simple fade of this length.
    static let reducedMotionFadeDuration: Double = 0.3
}

/// Where the harness is in its open/close lifecycle.
enum HarnessPhase: Equatable {
    case resting, entering, active, exiting
}

/// What the assistant is doing while the harness is open.
enum HarnessState: String, CaseIterable, Identifiable {
    case listening, thinking, tool, speaking
    var id: String { rawValue }
    var title: String {
        switch self {
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .tool: "Tool"
        case .speaking: "Speaking"
        }
    }
}

/// Single source of truth for the harness. The Action button intent and the UI both drive it.
@MainActor
@Observable
final class HarnessModel {
    static let shared = HarnessModel()

    private(set) var phase: HarnessPhase = .resting
    var state: HarnessState = .listening
    /// When the current phase began; the views derive animation progress from it.
    private(set) var phaseChangedAt: Date = .now
    /// Entrance progress when the current phase began (lets a close interrupt an open smoothly).
    private(set) var transitionStartProgress: Double = 0
    /// System Reduce Motion, captured when each phase starts so a transition's timing never changes mid-way.
    private(set) var reduceMotion = UIAccessibility.isReduceMotionEnabled
    /// Where the listening level comes from (switchable in the debug panel).
    var levelSource: LevelSourceKind = .microphone
    /// Frame-rate overlay (debug panel).
    var showFPS = false
    /// Moryx's current tool plan, shown under the sphere. Empty = nothing running.
    var toolSteps: [ToolStep] = []
    /// Result cards shown under the tool steps. Non-empty = sphere moves up and shrinks.
    var cards: [ResultCard] = [] {
        didSet { if cards.count > oldValue.count { cardsHidden = false } } // a new card always shows
    }
    /// Cards swiped away (kept, and a waiting confirm card keeps waiting): the sphere returns to full size.
    var cardsHidden = false
    /// Cards are on screen: the sphere moves up and shrinks.
    var showsCards: Bool { !cards.isEmpty && !cardsHidden }
    /// Mute (bottom of the screen): the mic stays off so nothing you or the room say interrupts a reply.
    var micMuted = false {
        didSet {
            guard micMuted != oldValue else { return }
            if micMuted { MicrophoneEngine.shared.stop() } else { startMicIfBrainReady() }
        }
    }
    /// The text box has focus: the mic stops so speech in the room can't send a second request while you type
    /// (anything half-heard is dropped), and comes back afterwards unless muted.
    var isTyping = false {
        didSet {
            guard isTyping != oldValue else { return }
            if isTyping { MicrophoneEngine.shared.stop() } else { startMicIfBrainReady() }
        }
    }
    /// Live caption under the sphere (your words, or Moryx's reply). nil = nothing to show.
    var caption: Caption?

    /// A tap anywhere on the open screen: while typing it just puts the keyboard away (the text stays, nothing
    /// is sent); otherwise it ends your spoken turn now.
    func screenTapped() {
        if isTyping { isTyping = false } else if phase == .active { LiveTranscriber.shared.sendNow() }
    }

    /// The multiline text box changed. Return types a newline there, so a newline means "send": the text box
    /// gets back "" when it was sent, or the text without newlines when it couldn't be (blank, or Moryx busy).
    func typedChanged(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else { return text }
        let flat = text.filter { !$0.isNewline }
        return sendTyped(flat) ? "" : flat
    }

    /// Sends typed text as your turn, exactly like a spoken one. False (and nothing changes) when it's blank or
    /// Moryx is still answering, which speech can't interrupt either.
    @discardableResult
    func sendTyped(_ text: String) -> Bool {
        let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, !TurnRunner.shared.isRunning else { return false }
        caption = Caption(speaker: .user, text: request)
        TurnRunner.shared.submit(request)
        return true
    }

    /// Action button: open when resting, close when open or opening.
    /// Moryx stays on across app switches and relaunches until the Action button turns it off.
    var isOn = UserDefaults.standard.bool(forKey: "moryx.isOn") {
        didSet { UserDefaults.standard.set(isOn, forKey: "moryx.isOn") }
    }

    /// When the app last came to the foreground (or launched).
    @ObservationIgnored private(set) var lastForegroundAt = Date.distantPast

    func didEnterForeground() { lastForegroundAt = .now }

    /// Action button: from outside the app it always opens Moryx (never closes it); inside the app it toggles.
    /// A press that arrives just after the app came forward counts as "from outside": iOS may have
    /// already resumed Moryx by then, and toggling would close it mid-entrance.
    func actionButtonPressed() {
        let fromOutside = UIApplication.shared.applicationState != .active
            || Date.now.timeIntervalSince(lastForegroundAt) < HarnessTimings.foregroundSettle
        guard fromOutside else {
            // Mid-sentence, the button sends what you've said; otherwise it turns Moryx off.
            let unsent = !LiveTranscriber.shared.pendingText.trimmingCharacters(in: .whitespaces).isEmpty
            if unsent && phase == .active && !TurnRunner.shared.isRunning { return LiveTranscriber.shared.sendNow() }
            return toggle()
        }
        isOn = true
        switch phase {
        case .resting: resumeIfOn()
        case .exiting: toggle()
        case .entering, .active: break
        }
    }

    /// Back in the foreground (or launched): replay the entrance if Moryx was left on.
    func resumeIfOn() {
        guard isOn, phase == .resting else { return }
        state = .listening
        setPhase(.entering)
    }

    /// Leaving the app or a system audio interruption: stop the mic now, keep Moryx on for when you return.
    func suspend() {
        guard phase != .resting else { return }
        setPhase(.resting)
    }

    func toggle() {
        let progress = entranceProgress(at: .now)
        switch phase {
        case .resting, .exiting:
            isOn = true
            let fresh = phase == .resting || progress < IslandTunables.freshOpenThreshold
            if fresh {
                state = .listening
                clearResults()
            }
            setPhase(.entering, startProgress: fresh ? 0 : progress)
        case .entering, .active:
            isOn = false
            setPhase(.exiting, startProgress: progress)
        }
    }

    /// 0 = dots inside the island, 1 = full sphere. Derived from time, so it is smooth at any frame rate.
    func entranceProgress(at date: Date) -> Double {
        let elapsed = max(date.timeIntervalSince(phaseChangedAt), 0)
        switch phase {
        case .resting: return 0
        case .active: return 1
        case .entering:
            let delay = (reduceMotion || transitionStartProgress > 0) ? 0 : HarnessTimings.popDuration
            return min(transitionStartProgress + max(elapsed - delay, 0) / enterDuration, 1)
        case .exiting:
            return max(transitionStartProgress - elapsed / exitDuration, 0)
        }
    }

    /// How long the current transition has left to run (seconds), counting time already elapsed.
    var remainingTransitionTime: Double {
        let total: Double
        switch phase {
        case .entering:
            let delay = (reduceMotion || transitionStartProgress > 0) ? 0 : HarnessTimings.popDuration
            total = delay + (1 - transitionStartProgress) * enterDuration
        case .exiting:
            total = transitionStartProgress * exitDuration
        default:
            return 0
        }
        return max(total - Date.now.timeIntervalSince(phaseChangedAt), 0)
    }

    private var enterDuration: Double {
        reduceMotion ? HarnessTimings.reducedMotionFadeDuration : HarnessTimings.entranceDuration
    }
    private var exitDuration: Double {
        reduceMotion ? HarnessTimings.reducedMotionFadeDuration : HarnessTimings.exitDuration
    }

    /// Called when the app becomes visible. If the Action button opened Moryx from another app, the
    /// entrance clock started while iOS was still opening the app — restart it so it's actually seen.
    func restartEntranceIfLaunching() {
        guard phase == .entering, transitionStartProgress == 0 else { return }
        phaseChangedAt = .now.addingTimeInterval(HarnessTimings.launchSettleDelay)
    }

    /// Called by the view when the entrance or exit animation has finished.
    func finishTransition() {
        switch phase {
        case .entering: setPhase(.active)
        case .exiting:
            setPhase(.resting)
            clearResults()
        default: break
        }
    }

    /// Moryx closed or opened fresh: no steps, cards or caption, waiting changes are dropped (never applied), and
    /// the conversation ends (its memory and short ids go).
    func clearResults() {
        toolSteps = []; cards = []; caption = nil; cardsHidden = false
        PendingChanges.shared.dropAll()
        ConversationMemory.shared.clear()
    }

    /// Starts the microphone once Moryx is open and the brain is ready. Called on open and when loading ends.
    func startMicIfBrainReady() {
        guard phase == .entering || phase == .active, BrainEngine.shared.phase == .ready, !micMuted, !isTyping
        else { return }
        MicrophoneEngine.shared.requestStart()
    }

    private func setPhase(_ newPhase: HarnessPhase, startProgress: Double = 0) {
        phase = newPhase
        phaseChangedAt = .now
        transitionStartProgress = startProgress
        reduceMotion = UIAccessibility.isReduceMotionEnabled

        // The microphone runs only while the harness is open and the brain has loaded (during the warm-up it
        // would caption speech over the loading bar). The models load when Moryx turns on and unload only when
        // it's turned off (leaving the app keeps them).
        switch newPhase {
        case .entering:
            BrainEngine.shared.turnOn()
            startMicIfBrainReady()
        case .exiting:
            isTyping = false // its restart is a no-op now: the phase is no longer open
            MicrophoneEngine.shared.stop()
            TurnRunner.shared.cancel()
            if !isOn { BrainEngine.shared.turnOff() }
        case .resting:
            isTyping = false
            MicrophoneEngine.shared.stop()
            TurnRunner.shared.cancel()
        case .active: break
        }
    }
}
