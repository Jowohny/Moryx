import Foundation
import Observation

// MARK: - Tunables
private nonisolated enum Tunables {
    /// Phrases that always get high effort, whatever d1 and the Thinking setting say.
    static let thinkPhrases = ["think about it", "think it through", "take your time", "think hard"]
    static let textKey = "personality.text"
    static let thinkingKey = "personality.thinking"
}

/// How readily Moryx thinks harder: moves d1's effort one level down (Quick) or up (Thorough).
nonisolated enum ThinkingSetting: String, CaseIterable, Sendable {
    case quick, balanced, thorough

    var title: String {
        switch self {
        case .quick: "Quick"
        case .balanced: "Balanced"
        case .thorough: "Thorough"
        }
    }

    func adjust(_ effort: Effort) -> Effort {
        let shift = switch self {
        case .quick: -1
        case .balanced: 0
        case .thorough: 1
        }
        return Effort(rawValue: min(max(effort.rawValue + shift, Effort.low.rawValue), Effort.high.rawValue))!
    }
}

/// Moryx's personality text (goes into the 8B's system prompt) and the Thinking setting. Edited in the debug panel.
@MainActor
@Observable
final class Personality {
    static let shared = Personality()

    var text = UserDefaults.standard.string(forKey: Tunables.textKey) ?? "" {
        didSet { UserDefaults.standard.set(text, forKey: Tunables.textKey) }
    }
    var thinking = ThinkingSetting(rawValue: UserDefaults.standard.string(forKey: Tunables.thinkingKey) ?? "")
        ?? .balanced {
        didSet { UserDefaults.standard.set(thinking.rawValue, forKey: Tunables.thinkingKey) }
    }

    /// "Take your time", "think about it"…: the user asked for careful thought.
    nonisolated static func wantsThinking(_ request: String) -> Bool {
        let lowered = request.lowercased()
        return Tunables.thinkPhrases.contains { lowered.contains($0) }
    }
}
