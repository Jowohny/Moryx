import SwiftUI

// MARK: - Tunables
enum CaptionTunables {
    /// Gap (pt) between the sphere's loudest reach and the caption.
    static let gapBelowSphere: CGFloat = 8
    static let fontSize: CGFloat = 17
    /// Height (pt) of one caption line; layout reserves lines × this.
    static let lineHeight: CGFloat = 23
    /// Lines shown normally, and when cards are showing.
    static let maxLines = 12
    static let compactMaxLines = 8
    /// Side margins (pt).
    static let horizontalPadding: CGFloat = 32
    /// Your words: normal opacity, and while Moryx thinks.
    static let userOpacity: Double = 0.9
    static let userThinkingOpacity: Double = 0.5
    /// Moryx's reply: spoken words vs. words not spoken yet.
    static let spokenOpacity: Double = 1
    static let unspokenOpacity: Double = 0.35
    /// For Moryx's reply, keep this many already-spoken words before the current one in view.
    static let spokenWordsKept = 6
    /// Fade time for new words and the karaoke highlight.
    static let wordFadeDuration: Double = 0.12
}

/// Live caption under the sphere: your words as you talk, or Moryx's reply karaoke-style as it speaks.
struct CaptionView: View {
    let caption: Caption
    let state: HarnessState
    let compact: Bool

    private typealias T = CaptionTunables

    var body: some View {
        Text(attributed)
            .font(.system(size: T.fontSize, weight: .medium))
            .multilineTextAlignment(.center)
            .lineLimit(compact ? T.compactMaxLines : T.maxLines)
            // Your words: keep the newest in view. Moryx: the window below already starts near the spoken word.
            .truncationMode(caption.speaker == .user ? .head : .tail)
            .animation(.easeOut(duration: T.wordFadeDuration), value: caption)
            .animation(.easeOut(duration: 0.3), value: state)
            .padding(.horizontal, T.horizontalPadding)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
    }

    private var attributed: AttributedString {
        let words = caption.words
        var result = AttributedString()
        switch caption.speaker {
        case .user:
            let thinking = state == .thinking || state == .tool
            var run = AttributedString(words.joined(separator: " "))
            run.foregroundColor = .white.opacity(thinking ? T.userThinkingOpacity : T.userOpacity)
            result = run
        case .moryx:
            let start = max(0, caption.spokenWordCount - T.spokenWordsKept)
            for (index, word) in words.enumerated().dropFirst(start) {
                var run = AttributedString((index > start ? " " : "") + word)
                let spoken = index < caption.spokenWordCount
                run.foregroundColor = Palette.sage.opacity(spoken ? T.spokenOpacity : T.unspokenOpacity)
                result += run
            }
        }
        return result
    }
}
