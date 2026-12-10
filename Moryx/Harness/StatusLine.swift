import SwiftUI
import UIKit

// MARK: - Tunables
enum StatusLineTunables {
    static let fontSize: CGFloat = 15
    static let textOpacity: Double = 0.6
    /// Seconds of silence (no words heard) before the "I'm listening" hint shows.
    static let idleHintDelay: Double = 5
    static let idleHint = "Go ahead, I'm listening."
    static let buttonTopPadding: CGFloat = 10
    static let system2MissingText = "Brain still downloading — quick answers only"
    static let lowMemoryText = "Phone is low on memory — quick answers only"
    static let downloadStoppedText = "Brain download paused — quick answers only"
}

/// What shows under the sphere when there's no caption: a problem (with a fix) or an idle hint.
struct StatusLine: View {
    let mic: MicrophoneEngine
    let transcriber: LiveTranscriber

    @State private var idleHintVisible = false
    private typealias T = StatusLineTunables

    var body: some View {
        Group {
            if mic.permission == .denied {
                message("Microphone access is off.", action: "Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            } else if mic.lastError != nil {
                message("Couldn't start the microphone.", action: "Try again") { mic.retryIfNeeded() }
            } else if case .failed = BrainEngine.shared.phase {
                message("Couldn't load the brain.", action: "Try again") { BrainEngine.shared.turnOn() }
            } else if BrainEngine.shared.system2Missing {
                downloadStatus
            } else if BrainEngine.shared.system2SkippedForMemory {
                message(T.lowMemoryText, action: "Try again") {
                    BrainEngine.shared.turnOff()
                    BrainEngine.shared.turnOn()
                }
            } else if transcriber.isUnavailable {
                message("Speech recognition isn't available right now.")
            } else if idleHintVisible {
                message(T.idleHint)
            }
        }
        .frame(maxWidth: .infinity)
        .transition(.opacity)
        .animation(.easeOut(duration: 0.3), value: idleHintVisible)
        .task {
            try? await Task.sleep(for: .seconds(T.idleHintDelay))
            idleHintVisible = true
        }
    }

    /// The 8B isn't downloaded yet: say so, and offer to resume when nothing is downloading.
    @ViewBuilder
    private var downloadStatus: some View {
        let downloader = ModelDownloader.shared
        switch downloader.state {
        case .downloading, .verifying:
            message(T.system2MissingText)
        case .needsSpace(let bytes):
            message(String(format: "Free up %.1f GB to finish downloading the brain.", Double(bytes) / 1e9),
                    action: "Try again") { downloader.start() }
        case .failed, .idle, .done:
            message(T.downloadStoppedText, action: "Resume") { downloader.start() }
        }
    }

    private func message(_ text: String, action: String? = nil, perform: @escaping () -> Void = {}) -> some View {
        VStack(spacing: T.buttonTopPadding) {
            Text(text)
                .font(.system(size: T.fontSize, weight: .medium))
                .foregroundStyle(.white.opacity(T.textOpacity))
            if let action {
                Button(action, action: perform)
                    .font(.system(size: T.fontSize, weight: .semibold))
                    .foregroundStyle(Palette.glacier)
            }
        }
        .multilineTextAlignment(.center)
    }
}
