import AppIntents

/// Bound to the Action button: from outside the app it opens Moryx; inside the app it toggles it on/off.
/// Assign it in Settings › Action Button › Shortcut › Moryx › Summon Moryx.
struct SummonMoryxIntent: AppIntent {
    static let title: LocalizedStringResource = "Summon Moryx"
    static let description = IntentDescription("Opens Moryx, or closes it if it's already open.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        HarnessModel.shared.actionButtonPressed()
        return .result()
    }
}

struct MoryxShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SummonMoryxIntent(),
            phrases: ["Summon \(.applicationName)"],
            shortTitle: "Summon Moryx",
            systemImageName: "circle.hexagongrid"
        )
    }
}
