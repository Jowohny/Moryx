import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Largest cosine drift from the official model's fp32 answers accepted on the Neural Engine.
    static let maxDrift = 0.02
}

nonisolated struct EmbedCheckResult: Sendable {
    let total: Int
    /// Requests whose closest tool differs from the reference's.
    let wrongTop: Int
    let maxDrift: Double
    let medianMs: Double
    var failures: [String] = []
    var passed: Bool { wrongTop == 0 && maxDrift <= Tunables.maxDrift }
}

/// "Does the tool finder on this phone give the original model's answers?" 8 requests against 8 tool
/// descriptions. `reference` is Qwen/Qwen3-Embedding-0.6B in fp32 on a Mac (tools/d1_probe/qwen_check_ref.py,
/// 2026-12-07); the wording below must not change, or the reference no longer applies.
nonisolated enum EmbedChecks {
    private static let tools = [
        "weather: current conditions and forecast for a place", "messages: send and read text messages",
        "notes: create, find and edit notes", "calendar: events and meetings on the user's calendar",
        "reminders: create and complete reminders", "music: play songs, albums and playlists",
        "maps: directions, travel time and places nearby", "stripe: payments, invoices and customers",
    ]

    /// Each request's cosine with every tool above, in order.
    private static let reference: [(String, [Double])] = [
        ("is it going to rain in Boston tomorrow", [0.7820, 0.4195, 0.4073, 0.4295, 0.4172, 0.3668, 0.5438, 0.3402]),
        ("text mom that I'm running late", [0.4117, 0.5382, 0.4713, 0.4549, 0.5338, 0.3580, 0.5455, 0.3766]),
        ("save this idea to my notes", [0.4047, 0.4540, 0.7330, 0.5120, 0.6062, 0.4553, 0.4685, 0.4077]),
        ("what's on my schedule this afternoon", [0.5116, 0.5073, 0.5674, 0.7152, 0.6053, 0.5466, 0.5954, 0.4964]),
        ("remind me to buy milk at 6", [0.3856, 0.5038, 0.5062, 0.5293, 0.6975, 0.4944, 0.4972, 0.4175]),
        ("play some lo-fi beats", [0.4239, 0.4648, 0.4993, 0.4359, 0.4663, 0.7187, 0.4937, 0.4305]),
        ("how long is the drive to the airport", [0.4801, 0.3883, 0.3725, 0.3882, 0.3789, 0.3981, 0.6213, 0.3600]),
        ("send the client an invoice for 200 dollars", [0.4053, 0.5784, 0.5472, 0.4692, 0.5763, 0.4399, 0.4584, 0.6626]),
    ]

    static func run() async throws -> EmbedCheckResult {
        let engine = EmbedEngine.shared
        try await engine.load()
        var docs: [[Float]] = []
        for tool in tools { docs.append(try await engine.embed(tool, query: false)) }
        var wrongTop = 0, maxDrift = 0.0, times: [Double] = [], failures: [String] = []
        for (request, ref) in reference {
            let start = ContinuousClock.now
            let q = try await engine.embed(request, query: true)
            let elapsed = ContinuousClock.now - start
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            let got = docs.map { Double(EmbedEngine.cosine(q, $0)) }
            let drift = zip(ref, got).map { abs($0 - $1) }.max()!
            maxDrift = max(maxDrift, drift)
            let top = got.indices.max { got[$0] < got[$1] }!, refTop = ref.indices.max { ref[$0] < ref[$1] }!
            if top != refTop { wrongTop += 1 }
            if top != refTop || drift > Tunables.maxDrift {
                failures.append(String(format: "%@ → %@ (drift %.3f)", request, tools[top], drift))
            }
        }
        times.sort()
        return EmbedCheckResult(total: reference.count, wrongTop: wrongTop, maxDrift: maxDrift,
                                medianMs: times[times.count / 2], failures: failures)
    }
}
