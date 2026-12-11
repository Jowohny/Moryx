import AVFAudio
import CoreMedia
import Speech
import Observation

// MARK: - Tunables
nonisolated enum TranscriberTunables {
    /// Show words before they're final (they may correct themselves as more audio arrives).
    static let showVolatileResults = true
    /// No new words for this long ends your turn and sends it to Moryx.
    static let pauseSeconds: Double = 1
}

/// On-device speech-to-text (SpeechAnalyzer). Runs while the mic runs, writes what you say into
/// `HarnessModel.caption`, and sends it to `TurnRunner` after a pause (or at once with `sendNow()`).
/// While Moryx is answering, what it hears is ignored.
@MainActor
@Observable
final class LiveTranscriber {
    static let shared = LiveTranscriber()

    /// True when on-device speech recognition couldn't start (no model for the language, download failed…).
    private(set) var isUnavailable = false
    /// What you've said since the last turn was sent.
    private(set) var pendingText = ""

    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var finalized = ""
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    /// End of the audio in the latest result, and how far has already been sent. A final result that arrives
    /// after its words were sent (tap, or a pause on volatile text) would otherwise be sent again.
    @ObservationIgnored private var heardThrough = CMTime.zero
    @ObservationIgnored private var sentThrough = CMTime.zero

    /// Starts transcribing buffers the mic tap sends through `feed`.
    func start(feed: TapProcessor) {
        stop()
        finalized = ""
        heardThrough = .zero
        sentThrough = .zero
        isUnavailable = false
        let (buffers, bufferInput) = AsyncStream<PCMChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
        feed.setFeed(bufferInput)

        tasks.append(Task {
            do {
                let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) ?? Locale(identifier: "en-US")
                let reporting: Set<SpeechTranscriber.ReportingOption> =
                    TranscriberTunables.showVolatileResults ? [.volatileResults, .fastResults] : []
                let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                    reportingOptions: reporting, attributeOptions: [])
                // First use downloads the on-device speech model for this language.
                if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await install.downloadAndInstall()
                }
                guard !Task.isCancelled else { return }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    isUnavailable = true
                    return
                }

                let analyzer = SpeechAnalyzer(modules: [transcriber])
                self.analyzer = analyzer
                let (inputs, analyzerInput) = AsyncStream<AnalyzerInput>.makeStream()
                try await analyzer.start(inputSequence: inputs)

                tasks.append(Task.detached { await Self.convert(buffers, to: format, into: analyzerInput) })
                for try await result in transcriber.results {
                    guard !TurnRunner.shared.isRunning else { continue } // Moryx is answering
                    guard result.range.start >= sentThrough else { continue } // words already sent
                    heardThrough = result.range.end
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalized += text
                        pendingText = finalized
                    } else {
                        pendingText = finalized + text
                    }
                    show(pendingText)
                }
            } catch {
                if !Task.isCancelled { isUnavailable = true }
                print("Transcriber:", error)
            }
        })
    }

    /// Ends your turn now: sends what you've said, if anything (tap or Action button, or after a pause).
    func sendNow() {
        pauseTask?.cancel()
        pauseTask = nil
        let request = pendingText.trimmingCharacters(in: .whitespacesAndNewlines)
        sentThrough = heardThrough
        finalized = ""
        pendingText = ""
        guard !request.isEmpty else { return }
        TurnRunner.shared.submit(request)
    }

    func stop() {
        pauseTask?.cancel()
        pauseTask = nil
        pendingText = ""
        tasks.forEach { $0.cancel() }
        tasks = []
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
    }

    private func show(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, HarnessModel.shared.phase == .active || HarnessModel.shared.phase == .entering
        else { return }
        HarnessModel.shared.caption = Caption(speaker: .user, text: trimmed)
        pauseTask?.cancel()
        pauseTask = Task {
            try? await Task.sleep(for: .seconds(TranscriberTunables.pauseSeconds))
            guard !Task.isCancelled else { return }
            sendNow()
        }
    }

    /// Mic buffers (hardware format) → the analyzer's format.
    nonisolated private static func convert(_ buffers: AsyncStream<PCMChunk>, to format: AVAudioFormat,
                                            into input: AsyncStream<AnalyzerInput>.Continuation) async {
        var converter: AVAudioConverter?
        for await chunk in buffers {
            let buffer = chunk.buffer
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: format)
            }
            guard let converter else { continue }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { continue }
            nonisolated(unsafe) var consumed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if consumed { status.pointee = .noDataNow; return nil }
                consumed = true
                status.pointee = .haveData
                return buffer
            }
            if error == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        }
        input.finish()
    }
}
