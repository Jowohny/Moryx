import Foundation

/// What's shown as text under the sphere: your words while you talk, or Moryx's reply while it speaks.
/// Speech recognition fills `text` live; text-to-speech advances `spokenWordCount` later.
struct Caption: Equatable, Sendable {
    enum Speaker: Equatable, Sendable { case user, moryx }

    var speaker: Speaker
    var text: String
    /// Moryx only: how many words have been spoken so far (drives the karaoke highlight).
    var spokenWordCount = 0

    var words: [Substring] { text.split(separator: " ") }
}
