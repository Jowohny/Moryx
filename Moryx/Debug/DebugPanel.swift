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
    @Environment(\.dismiss) private var dismiss
    @State private var system2Status = ""
    @State private var system2Reply = ""
    @State private var system2Busy = false
    @State private var d1Status = ""
    @State private var d1Detail = ""
    @State private var d1Busy = false
    @State private var embedStatus = ""
    @State private var embedDetail = ""
    @State private var embedBusy = false
    @State private var personality = Personality.shared
    @State private var turns = TurnRunner.shared
    @State private var toolPermissions = ToolPermissions.shared
    @State private var calendarStatus = CalendarStore.statusText
    @State private var remindersStatus = RemindersStore.statusText
    @State private var alarmsStatus = AlarmsStore.statusText
    @State private var contactsStatus = ContactsStore.statusText

    @ViewBuilder private var toolsSection: some View {
        let families = ToolRegistry.families.sorted { $0.key < $1.key }
        if !families.isEmpty {
            Section("Tools") {
                Button("Grant calendar access (\(calendarStatus))") {
                    Task { _ = await CalendarStore.requestAccess(); calendarStatus = CalendarStore.statusText }
                }
                Button("Grant reminders access (\(remindersStatus))") {
                    Task { _ = await RemindersStore.requestAccess(); remindersStatus = RemindersStore.statusText }
                }
                Button("Grant alarms access (\(alarmsStatus))") {
                    Task { _ = await AlarmsStore.requestAccess(); alarmsStatus = AlarmsStore.statusText }
                }
                Button("Grant contacts access (\(contactsStatus))") {
                    Task { _ = await ContactsStore.requestAccess(); contactsStatus = ContactsStore.statusText }
                }
                ForEach(families, id: \.key) { family, tools in
                    Toggle(family, isOn: Binding(get: { toolPermissions.familyOn(family) },
                                                 set: { toolPermissions.setFamily(family, on: $0) }))
                    ForEach(tools, id: \.name) { tool in
                        Picker(tool.name, selection: Binding(get: { toolPermissions.permission(tool) },
                                                             set: { toolPermissions.set($0, for: tool) })) {
                            Text("Off").tag(ToolPermission.off)
                            Text("Ask first").tag(ToolPermission.askFirst)
                            if tool.kind != .delete { Text("Allow").tag(ToolPermission.allow) }
                        }
                    }
                }
                Stepper("Max changes without asking: \(toolPermissions.maxChangesPerTurn)",
                        value: $toolPermissions.maxChangesPerTurn, in: 1...10)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(model.phase == .resting ? "Open Moryx" : "Close Moryx") { model.toggle() }
                    Button("Open setup") { hasCompletedSetup = false }
                    Button("Run sample plan") { model.runSamplePlan(failing: false) }
                    Button("Run failing plan") { model.runSamplePlan(failing: true) }
                    NavigationLink("Benchmark & gate") { BenchmarkView { dismiss() } }
                }

                Section {
                    TextField("e.g. Warm and a little playful", text: $personality.text, axis: .vertical)
                        .lineLimit(2...6)
                    Picker("Thinking", selection: $personality.thinking) {
                        ForEach(ThinkingSetting.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Personality")
                } footer: {
                    Text("Goes into the 8B's instructions. Quick thinks one level less than d1 decides, Thorough one more.")
                }

                if let t = turns.last {
                    Section("Last turn") {
                        Text(t.request).font(.footnote)
                        if t.probabilities.count == 3 {
                            row("Route", String(format: "answer %.0f%% · tools %.0f%% · think %.0f%%",
                                                t.probabilities[0] * 100, t.probabilities[1] * 100,
                                                t.probabilities[2] * 100))
                        }
                        row("Effort", "\(t.d1Effort) → \(t.effort)")
                        row("Think tokens", "\(t.thinkTokens)")
                        row("First token", String(format: "%.0f ms", t.ttftMs))
                        row("Speed", String(format: "%.1f tok/s", t.tokensPerSecond))
                        row("Tools turn", "\(t.toolsTurn ? "yes" : "no") (\(t.toolsReason))")
                        if !t.shortlist.isEmpty { row("Shortlist", t.shortlist.joined(separator: "\n")) }
                        if t.toolsTurn {
                            row("Rounds", "\(t.rounds)")
                            row("Calls", t.calls.isEmpty ? "none" : t.calls.joined(separator: "\n"))
                        }
                        if let error = t.error { Text(error).foregroundStyle(.red).font(.footnote) }
                    }
                }

                Section("Models") {
                    row("System 1 (D1-OMNI-600M)", ModelStore.d1.allSatisfy(ModelStore.isReady) ? "Ready" : "Missing")
                    row("Tool finder (Qwen3-Embedding)", ModelStore.embed.allSatisfy(ModelStore.isReady) ? "Ready" : "Missing")
                    row("System 2 (LFM2.5-8B-A1B)", ModelStore.isReady(ModelStore.system2) ? "Ready" : "Missing")
                    row("Download", downloadStatus)
                    row("Brain", brainStatus)
                    Button("Delete downloaded models", role: .destructive) { ModelDownloader.shared.deleteAll() }
                }

                Section("System 1 (d1, Neural Engine)") {
                    Button("Run checks") { checkD1() }
                        .disabled(d1Busy)
                    if d1Busy { ProgressView() }
                    if !d1Status.isEmpty { Text(d1Status).font(.footnote.monospacedDigit()) }
                    if !d1Detail.isEmpty { Text(d1Detail).font(.footnote) }
                }

                Section("Tool finder (Qwen3-Embedding, Neural Engine)") {
                    Button("Run checks") { checkEmbed() }
                        .disabled(embedBusy)
                    if embedBusy { ProgressView() }
                    if !embedStatus.isEmpty { Text(embedStatus).font(.footnote.monospacedDigit()) }
                    if !embedDetail.isEmpty { Text(embedDetail).font(.footnote) }
                }

                Section("System 2 (8B, GPU)") {
                    Button("Say hi") { sayHiSystem2() }
                        .disabled(system2Busy)
                    if system2Busy { ProgressView() }
                    if !system2Status.isEmpty { Text(system2Status).font(.footnote.monospacedDigit()) }
                    if !system2Reply.isEmpty { Text(system2Reply).font(.footnote) }
                }

                toolsSection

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

                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent("Speech gate") {
                            Text(db(mic.speechGateDB)).monospacedDigit()
                        }
                        Slider(value: Bindable(mic).speechGateDB, in: -70 ... -10, step: 1) {
                        } minimumValueLabel: {
                            Text("-70").font(.caption2)
                        } maximumValueLabel: {
                            Text("-10").font(.caption2)
                        }
                        Text("Slide left/right for higher/lower microphone sensitivity.").font(.caption2).opacity(0.6)
                        Text("Recommended Volume Floor: -30 dBFS").font(.caption2).opacity(0.6)
                    }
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

    private func checkD1() {
        d1Busy = true
        d1Detail = ""
        d1Status = "Loading (first time: about a minute)…"
        Task {
            do {
                let r = try await D1Checks.run()
                d1Status = String(format: "%@ · confident wrong %d · unsure %d · same %d/%d · drift %.3f · %.0f ms",
                                  r.passed ? "PASS" : "FAIL", r.confidentWrong, r.unsure, r.sameTop, r.total,
                                  r.maxDrift, r.medianMs)
                d1Detail = r.failures.map { "Differs: \($0)" }.joined(separator: "\n")
            } catch {
                d1Status = "Failed: \(error.localizedDescription)"
            }
            d1Busy = false
        }
    }

    private var brainStatus: String {
        let brain = BrainEngine.shared
        let systems = "S1 \(brain.system1Ready ? "ready" : "–") · S2 \(brain.system2Ready ? "ready" : "–")"
        switch brain.phase {
        case .unloaded: return "Unloaded"
        case .loading: return "Loading \(Int(brain.progress * 100))% · \(systems)"
        case .ready: return "Ready · \(systems)\(brain.system2SkippedForMemory ? " · 8B skipped (low memory)" : "")"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private func checkEmbed() {
        embedBusy = true
        embedDetail = ""
        embedStatus = "Loading (first time: about a minute)…"
        Task {
            do {
                let r = try await EmbedChecks.run()
                embedStatus = String(format: "%@ · wrong top %d/%d · drift %.3f · %.0f ms",
                                     r.passed ? "PASS" : "FAIL", r.wrongTop, r.total, r.maxDrift, r.medianMs)
                embedDetail = r.failures.map { "Differs: \($0)" }.joined(separator: "\n")
            } catch {
                embedStatus = "Failed: \(error.localizedDescription)"
            }
            embedBusy = false
        }
    }

    private func sayHiSystem2() {
        system2Busy = true
        system2Reply = ""
        system2Status = "Loading…"
        let engine = System2Engine.shared
        Task {
            do {
                try await engine.load()
                system2Status = "Generating…"
                for try await delta in engine.generate(system: "", user: "Say hi in one short sentence.",
                                                       maxTokens: System2Engine.maxResponseTokens) {
                    system2Reply += delta
                }
                if let s = engine.lastStats {
                    system2Status = String(format: "%.0f tok/s · TTFT %.0f ms", s.tokensPerSecond, s.ttftMs)
                }
            } catch {
                system2Status = "Failed: \(error.localizedDescription)"
            }
            system2Busy = false
        }
    }

    private var downloadStatus: String {
        switch ModelDownloader.shared.state {
        case .idle: "Idle"
        case .needsSpace(let bytes): "Needs \(bytes / 1_000_000) MB more space"
        case .downloading(let fraction): "\(Int(fraction * 100))%"
        case .verifying: "Verifying"
        case .failed(let message): message
        case .done: "Done"
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).monospacedDigit() }
    }

    private func db(_ value: Double) -> String {
        value <= -159 ? "—" : String(format: "%.1f dBFS", value)
    }
}

// MARK: - Sample tool plan (until the real agent drives toolSteps and cards)

extension HarnessModel {
    /// Plays a fake plan: "Finding contacts" is dropped mid-way (plan change); each other step adds
    /// its result card when it finishes. `failing` makes "Drafting email" fail.
    func runSamplePlan(failing: Bool) {
        if phase == .resting { toggle() }
        let plan: [(String, ResultCard.Content?)] = [
            ("Checking calendar", .calendar(.init(dayLabel: "Today", headline: "2 events left", events: [
                .init(title: "Design review", detail: "2:00 – 2:45 PM · Room B"),
                .init(title: "Dinner with Sam", detail: "7:30 PM · Ramen Nagi"),
            ]))),
            ("Finding contacts", nil),
            ("Checking weather", .weather(.init(location: "San Jose", temperature: 68, condition: "Partly cloudy",
                high: 72, low: 54, hourly: [.init(time: "3 PM", temperature: 70), .init(time: "4 PM", temperature: 69),
                .init(time: "5 PM", temperature: 67), .init(time: "6 PM", temperature: 64), .init(time: "7 PM", temperature: 61)]))),
            ("Drafting email", .emailDraft(.init(subject: "Running late", recipient: "Sam Lee",
                body: "Hey Sam — my review is running over, so I'll be about 15 minutes late to dinner. Order the gyoza without me."))),
            ("Reading groceries", .list(.init(title: "Groceries", items: [
                .init(text: "Eggs", done: true), .init(text: "Oat milk"), .init(text: "Spinach"), .init(text: "Coffee beans"),
            ]))),
        ]
        Task {
            try? await Task.sleep(for: .seconds(phase == .entering ? 1.4 : 0.2))
            cards = []
            state = .tool
            toolSteps = plan.map { ToolStep(summary: $0.0) }
            var results = Dictionary(uniqueKeysWithValues: zip(toolSteps.map(\.id), plan.map(\.1)))
            var index = 0
            while index < toolSteps.count {
                if toolSteps[index].summary == "Finding contacts" { // the plan changes: not needed after all
                    try? await Task.sleep(for: .seconds(0.6))
                    results[toolSteps[index].id] = nil
                    toolSteps.remove(at: index)
                    continue
                }
                toolSteps[index].status = .running
                try? await Task.sleep(for: .seconds(1.4))
                guard toolSteps.indices.contains(index) else { return } // cleared (Moryx closed)
                if failing && toolSteps[index].summary == "Drafting email" {
                    toolSteps[index].status = .failed
                    toolSteps.removeSubrange((index + 1)...)
                    break
                }
                toolSteps[index].status = .done
                if let content = results[toolSteps[index].id] ?? nil { cards.append(ResultCard(content: content)) }
                try? await Task.sleep(for: .seconds(0.35))
                index += 1
            }
            state = .speaking
        }
    }
}
