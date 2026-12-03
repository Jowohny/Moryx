import SwiftUI

// MARK: - Tunables
private enum Tunables {
    /// dBFS shown as an empty / full level bar.
    static let meterFloorDB: Double = -70
    static let meterCeilDB: Double = 0
    static let meterHeight: CGFloat = 10
}

/// Hidden testing panel (long-press the screen). Lets you drive states and see how the mic hears you.
struct DebugPanel: View {
    @Bindable var model: HarnessModel
    let mic: MicrophoneEngine
    @AppStorage(SetupView.completedKey) private var hasCompletedSetup = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(model.phase == .resting ? "Open Moryx" : "Close Moryx") { model.toggle() }
                    Button("Open setup") { hasCompletedSetup = false }
                    Button("Run sample plan") { model.runSamplePlan(failing: false) }
                    Button("Run failing plan") { model.runSamplePlan(failing: true) }
                }

                Section("State") {
                    Picker("State", selection: $model.state) {
                        ForEach(HarnessState.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Listening reacts to", selection: $model.levelSource) {
                        Text("Microphone").tag(LevelSourceKind.microphone)
                        Text("Fake voice").tag(LevelSourceKind.fake)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Show frame rate", isOn: $model.showFPS)
                }

                Section("Microphone") {
                    if mic.permission == .denied {
                        Text("Microphone access denied — enable it in Settings › Moryx.")
                            .foregroundStyle(.orange)
                    } else if !mic.isRunning {
                        Text("Open Moryx to start the microphone.")
                            .foregroundStyle(.secondary)
                    }
                    if let error = mic.lastError {
                        Text(error).foregroundStyle(.red).font(.footnote)
                    }
                    meter
                    row("Level", db(mic.diagnostics.dbfs))
                    row("Peak", db(mic.diagnostics.peakDB))
                    row("Room noise", db(mic.diagnostics.noiseFloorDB))
                    row("Microphone", mic.diagnostics.portName)
                    row("Type", mic.diagnostics.portType)
                    row("Sample rate", mic.diagnostics.sampleRate > 0
                        ? "\(Int(mic.diagnostics.sampleRate)) Hz" : "—")
                    row("Buffer delay", mic.diagnostics.ioBufferMs > 0
                        ? String(format: "%.1f ms", mic.diagnostics.ioBufferMs) : "—")
                    row("Echo & noise handling", mic.diagnostics.voiceProcessing ? "On" : "Off")
                }

                Section {
                    recordControls
                } header: {
                    Text("Record test")
                } footer: {
                    Text("Records \(Int(DiagnosticsTunables.recordSeconds)) seconds into memory so you can hear exactly what the phone picked up. Nothing is saved.")
                }
            }
            .navigationTitle("Debug")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }

    private var meter: some View {
        GeometryReader { proxy in
            let fraction = { (value: Double) in
                CGFloat(min(max((value - Tunables.meterFloorDB) / (Tunables.meterCeilDB - Tunables.meterFloorDB), 0), 1))
            }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.1))
                Capsule().fill(Palette.glacier)
                    .frame(width: proxy.size.width * fraction(mic.diagnostics.dbfs))
                Rectangle().fill(.white)
                    .frame(width: 2)
                    .offset(x: proxy.size.width * fraction(mic.diagnostics.peakDB))
            }
        }
        .frame(height: Tunables.meterHeight)
        .animation(.linear(duration: 1 / DiagnosticsTunables.diagnosticsRate), value: mic.diagnostics.dbfs)
    }

    @ViewBuilder
    private var recordControls: some View {
        switch mic.recordState {
        case .recording(let progress):
            ProgressView(value: progress) { Text("Recording…") }
        case .playing:
            Label("Playing back…", systemImage: "speaker.wave.2")
        case .idle, .ready:
            HStack {
                Button("Record \(Int(DiagnosticsTunables.recordSeconds)) s") { mic.recordTest() }
                    .disabled(!mic.isRunning)
                Spacer()
                Button("Play") { mic.playTest() }
                    .disabled(mic.recordState != .ready || !mic.isRunning)
            }
            .buttonStyle(.borderless)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).monospacedDigit() }
    }

    private func db(_ value: Double) -> String {
        value <= -159 ? "—" : String(format: "%.1f dBFS", value)
    }
}

// MARK: - Sample tool plan (until the real agent drives toolSteps)

extension HarnessModel {
    /// Plays a fake 4-step plan: one step is skipped mid-way; optionally the third step fails.
    func runSamplePlan(failing: Bool) {
        if phase == .resting { toggle() }
        Task {
            try? await Task.sleep(for: .seconds(phase == .entering ? 1.4 : 0.2))
            state = .tool
            toolSteps = ["Finding contacts", "Checking calendar", "Drafting email", "Sending email"]
                .map { ToolStep(summary: $0) }
            for step in 0..<4 {
                guard toolSteps.indices.contains(step) else { break }
                if step == 1 { // the plan changes: this tool isn't needed after all
                    try? await Task.sleep(for: .seconds(0.6))
                    toolSteps.remove(at: 1)
                }
                guard toolSteps.indices.contains(step) else { break }
                toolSteps[step].status = .running
                try? await Task.sleep(for: .seconds(1.6))
                guard toolSteps.indices.contains(step) else { return } // cleared (Moryx closed)
                if failing && step == 1 {
                    toolSteps[step].status = .failed
                    toolSteps.removeSubrange((step + 1)...)
                    break
                }
                toolSteps[step].status = .done
                try? await Task.sleep(for: .seconds(0.35))
            }
            try? await Task.sleep(for: .seconds(0.8))
            toolSteps = []
            state = .speaking
        }
    }
}
