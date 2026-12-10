import SwiftUI

/// Runs sub-project 1's gate and shows the last result. The panel closes during the run so the sphere is
/// what's on screen; the main screen shows a short PASS/FAIL when it ends.
struct BenchmarkView: View {
    @State private var gate = GateRun.shared
    /// Closes the whole debug sheet, not just this page.
    let closePanel: () -> Void

    var body: some View {
        Form {
            Section {
                Button("Run gate (about a minute)") {
                    closePanel()
                    gate.start()
                }
                .disabled(gate.running)
                if !gate.status.isEmpty { Text(gate.status).font(.footnote) }
            } footer: {
                Text("Opens Moryx, checks System 1, then lets the 8B write for 30 s while the sphere animates. "
                     + "Pass: p95 frame ≤ 9.5 ms, under 2% dropped frames, all checks pass.")
            }

            if let r = gate.result {
                Section("Last run") {
                    if !r.finished && !gate.running {
                        Text("Incomplete — the app was killed").foregroundStyle(.red)
                    } else {
                        row("Result", r.passed ? "PASS" : "FAIL")
                        if let error = r.error { Text(error).foregroundStyle(.red).font(.footnote) }
                    }
                    row("8B speed", String(format: "%.1f tok/s · %d tok", r.tokensPerSecond, r.tokens))
                    row("First token", String(format: "%.0f ms", r.ttftMs))
                    row("Frames p95", String(format: "%.2f ms (%d frames)", r.frame.p95Ms, r.frame.frames))
                    row("Dropped", String(format: "%.2f%%", r.frame.droppedPercent))
                    row("Peak app memory", String(format: "%.0f MB", r.peakFootprintMB))
                    row("Peak phone wired", String(format: "%.0f MB", r.peakWiredMB))
                    row("d1", "\(r.d1Passed ? "PASS" : "FAIL") · \(r.d1Summary)")
                    row("Tool finder", "\(r.embedPassed ? "PASS" : "FAIL") · \(r.embedSummary)")
                    row("System 1 still loaded", r.system1StillLoaded ? "Yes" : "No")
                }
            }
        }
        .navigationTitle("Benchmark & gate")
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).monospacedDigit().font(.footnote) }
    }
}
