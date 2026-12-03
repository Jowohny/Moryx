import Foundation

/// One tool call in Moryx's plan. Plain data, so the in-app carousel uses it today and the
/// Dynamic Island Live Activity can use the same type later (Codable + Hashable fit ActivityKit's ContentState).
struct ToolStep: Identifiable, Codable, Hashable, Sendable {
    enum Status: String, Codable, Hashable, Sendable {
        case upcoming, running, done, failed
    }

    var id = UUID()
    /// 2–3 words that get the point across, e.g. "Reading calendar".
    var summary: String
    var status: Status = .upcoming
}
