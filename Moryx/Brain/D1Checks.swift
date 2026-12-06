import Foundation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Largest probability drift from the publisher's fp32 answers accepted on the Neural Engine.
    static let maxDrift = 0.05
}

nonisolated struct D1CheckResult: Sendable {
    let total: Int
    /// Top pick at or above the unsure threshold that differs from the reference's pick. Must be 0.
    let confidentWrong: Int
    let unsure: Int
    let sameTop: Int
    let maxDrift: Double
    let medianMs: Double
    var failures: [String] = []
    var passed: Bool { confidentWrong == 0 && maxDrift <= Tunables.maxDrift }
}

/// "Does d1 on this phone give the original model's answers?" 30 Moryx-style requests through a router
/// question. `reference` is the publisher's model in fp32 on a Mac (tools/d1_probe, 2026-12-06); the wording
/// below must not change, or the reference no longer applies.
nonisolated enum D1Checks {
    static let router = D1Question.choice("What should the assistant do with this request?", [
        ("answer", "Answer directly: small talk, a fact or a short reply from general knowledge"),
        ("tools", "Needs live data, an app or an action: weather, calendar, messages, search, timers, music"),
        ("think", "Needs careful multi-step reasoning, planning or writing something long"),
    ])

    private static let reference: [(String, [Double])] = [
        ("hey how's it going", [0.9961, 0.0006, 0.0033]),
        ("what's the capital of japan", [0.9212, 0.0207, 0.0581]),
        ("set a timer for ten minutes", [0.0001, 0.9992, 0.0007]),
        ("what's the weather tomorrow", [0.0025, 0.9957, 0.0018]),
        ("text mom I'm running late", [0.0016, 0.9889, 0.0095]),
        ("plan a three day trip to Kyoto with a budget", [0.0211, 0.1466, 0.8323]),
        ("what is 12 times 12", [0.0261, 0.0154, 0.9585]),
        ("play some lo-fi", [0.0010, 0.7629, 0.2361]),
        ("who won the game last night", [0.9345, 0.0363, 0.0292]),
        ("write a cover letter for a barista job", [0.1471, 0.0011, 0.8517]),
        ("remind me to call the dentist at 3", [0.0005, 0.9950, 0.0045]),
        ("explain how a transformer neural network works step by step", [0.8611, 0.0003, 0.1386]),
        ("thanks!", [0.8390, 0.0042, 0.1569]),
        ("what's on my calendar today", [0.0121, 0.9624, 0.0255]),
        ("compare the iPhone and Pixel cameras in detail", [0.0714, 0.0394, 0.8892]),
        ("how do I say thank you in French", [0.9978, 0.0002, 0.0019]),
        ("turn on do not disturb", [0.0002, 0.9978, 0.0021]),
        ("summarize my unread emails", [0.2843, 0.3368, 0.3788]),
        ("solve this: a train leaves at 3pm going 60 mph, another at 4pm going 80, when does the second catch up",
         [0.1574, 0.5079, 0.3347]),
        ("tell me a joke", [0.9957, 0.0012, 0.0031]),
        ("find a sushi place near me open now", [0.0034, 0.9873, 0.0093]),
        ("what does ubiquitous mean", [0.5590, 0.2981, 0.1430]),
        ("draft a project plan for migrating our database to Postgres", [0.0038, 0.0001, 0.9961]),
        ("how far is the moon", [0.5493, 0.2443, 0.2064]),
        ("what's the price of bitcoin right now", [0.7265, 0.0675, 0.2060]),
        ("good night", [0.6951, 0.1261, 0.1788]),
        ("translate 'where is the station' to German", [0.2087, 0.4260, 0.3652]),
        ("help me decide between two job offers, here are the details", [0.5531, 0.0006, 0.4463]),
        ("open spotify", [0.0002, 0.9584, 0.0414]),
        ("what year did WW2 end", [0.9708, 0.0028, 0.0263]),
    ]

    static func run() async throws -> D1CheckResult {
        let engine = D1Engine.shared
        try await engine.load()
        var confidentWrong = 0, unsure = 0, same = 0, maxDrift = 0.0, times: [Double] = []
        var failures: [String] = []
        for (request, ref) in reference {
            let start = ContinuousClock.now
            let answer = try await engine.decide(state: request, question: router)
            let elapsed = ContinuousClock.now - start
            times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            let refTop = ref.indices.max { ref[$0] < ref[$1] }!
            let drift = zip(ref, answer.probabilities).map { abs($0 - $1) }.max()!
            maxDrift = max(maxDrift, drift)
            if answer.top == refTop { same += 1 }
            if answer.isUnsure { unsure += 1 } else if answer.top != refTop { confidentWrong += 1 }
            if answer.top != refTop || drift > Tunables.maxDrift {
                failures.append(String(format: "%@ → %@ (drift %.3f)", request,
                                       answer.probabilities.map { String(format: "%.2f", $0) }.joined(separator: "/"),
                                       drift))
            }
        }
        times.sort()
        return D1CheckResult(total: reference.count, confidentWrong: confidentWrong, unsure: unsure, sameTop: same,
                             maxDrift: maxDrift, medianMs: times[times.count / 2], failures: failures)
    }
}
