import AVFAudio
import Speech
import Observation

// MARK: - Tunables
nonisolated enum TranscriberTunables {
    /// Show words before they're final (they may correct themselves as more audio arrives).
    static let showVolatileResults = true
}

/// On-device speech-to-text (SpeechAnalyzer). Runs while the mic runs and writes what you say
/// into `HarnessModel.caption`.
@MainActor
@Observable
final class LiveTranscriber {
    static let shared = LiveTranscriber()

    /// True when on-device speech recognition couldn't start (no model for the language, download failed…).
    private(set) var isUnavailable = false

    @ObservationIgnored private var analyzer: SpeechAnalyzer?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var finalized = ""

    /// Starts transcribing buffers the mic tap sends through `feed`.
    func start(feed: TapProcessor) {
        stop()
        finalized = ""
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
                    let text = String(result.text.characters)
                    if result.isFinal {
                        finalized += text
                        show(finalized)
                    } else {
                        show(finalized + text)
                    }
                }
            } catch {
                if !Task.isCancelled { isUnavailable = true }
                print("Transcriber:", error)
            }
        })
    }

    func stop() {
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
