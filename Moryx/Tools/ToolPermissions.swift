import Foundation
import Observation

// MARK: - Tunables
private enum Tunables {
    static let defaultMaxChanges = 1
    static let maxChangesRange = 1...10
}

/// The user's per-tool and per-family settings, saved in UserDefaults.
@MainActor @Observable final class ToolPermissions {
    static let shared = ToolPermissions()

    private let defaults: UserDefaults
    /// Bumped on every write so views reading a setting refresh.
    private var revision = 0

    var maxChangesPerTurn: Int {
        didSet {
            let n = min(max(maxChangesPerTurn, Tunables.maxChangesRange.lowerBound), Tunables.maxChangesRange.upperBound)
            if n != maxChangesPerTurn { maxChangesPerTurn = n; return }
            defaults.set(n, forKey: "tools.maxChangesPerTurn")
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.object(forKey: "tools.maxChangesPerTurn") as? Int ?? Tunables.defaultMaxChanges
        maxChangesPerTurn = min(max(saved, Tunables.maxChangesRange.lowerBound), Tunables.maxChangesRange.upperBound)
    }

    /// Reads allow by default, changes and deletes ask first. A delete is never `.allow`.
    func permission(_ tool: Tool) -> ToolPermission {
        _ = revision
        let saved = defaults.string(forKey: "tools.permission.\(tool.name)").flatMap(ToolPermission.init)
        switch tool.kind {
        case .read: return saved ?? .allow
        case .change: return saved ?? .askFirst
        case .delete: return saved == .off ? .off : .askFirst
        }
    }

    func set(_ p: ToolPermission, for tool: Tool) {
        defaults.set((tool.kind == .delete && p == .allow ? .askFirst : p).rawValue, forKey: "tools.permission.\(tool.name)")
        revision += 1
    }

    func familyOn(_ family: String) -> Bool {
        _ = revision
        return defaults.object(forKey: "tools.family.\(family)") as? Bool ?? true
    }

    func setFamily(_ family: String, on: Bool) {
        defaults.set(on, forKey: "tools.family.\(family)")
        revision += 1
    }
}
