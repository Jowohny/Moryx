import SwiftUI

// MARK: - Tunables
private enum Tunables {
    static let title = "Set up Moryx"
    static let subtitle = "Three quick steps and you can summon it from anywhere."
    static let cardCornerRadius: CGFloat = 22
    static let cardPadding: CGFloat = 16
    static let cardBackground = Color(hex: 0x121318)
    static let stepBadgeBackground = Color(hex: 0x1C2232)
    static let stepBadgeSize: CGFloat = 24
    /// Indent of card text so it lines up after the step badge.
    static let contentIndent: CGFloat = 34
    static let iconSize: CGFloat = 52
    static let doneCornerRadius: CGFloat = 16
    static let downloadSizeText = "5.5 GB"
    static let progressBarHeight: CGFloat = 4
}

/// First-launch setup: microphone access, how to summon Moryx, then downloading its brain. Reopen it from the debug panel.
struct SetupView: View {
    static let completedKey = "hasCompletedSetup"
    let onDone: () -> Void

    @State private var mic = MicrophoneEngine.shared
    @State private var downloader = ModelDownloader.shared
    @Environment(\.openURL) private var openURL
    /// Which "how to open" sections are expanded; the recommended one starts open.
    @State private var expanded: Set<String> = ["Action button"]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "circle.hexagongrid")
                    .font(.system(size: Tunables.iconSize, weight: .light))
                    .foregroundStyle(Palette.glacier)
                    .padding(.top, 40)
                Text(Tunables.title)
                    .font(.system(size: 26, weight: .semibold))
                Text(Tunables.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 6)

                card(step: 1, title: "Microphone", trailing: micTrailing) {
                    Text("Moryx listens only while it's open.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }

                card(step: 2, title: "Choose how to open Moryx", trailing: EmptyView()) {
                    method("Action button", recommended: true, steps: [
                        "Settings › Action Button",
                        "Swipe to **Shortcut**",
                        "Choose **Moryx › Summon Moryx**",
                    ])
                    method("Back Tap", steps: [
                        "In Shortcuts, make a shortcut with **Summon Moryx**",
                        "Settings › Accessibility › Touch › Back Tap",
                        "Pick **Double Tap**, then your shortcut",
                    ], link: ("Open Shortcuts", URL(string: "shortcuts://")!))
                    method("Siri", steps: ["Say **\"Summon Moryx\"**"])
                }

                card(step: 3, title: "Download Moryx's brain", trailing: downloadTrailing) {
                    downloadBody
                }

                Button(action: onDone) {
                    Text("Done")
                        .font(.headline)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Palette.glacier, in: .rect(cornerRadius: Tunables.doneCornerRadius))
                }
                .padding(.top, 6)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 30)
        }
        .scrollIndicators(.hidden)
        .background(Palette.background.ignoresSafeArea())
    }

    // MARK: Pieces

    @ViewBuilder
    private var downloadTrailing: some View {
        switch downloader.state {
        case .done:
            Text("Done ✓").font(.subheadline).foregroundStyle(Palette.glacier)
        case .downloading, .verifying:
            Button("Pause") { downloader.pause() }.font(.subheadline)
        case .idle where downloader.fraction > 0, .failed:
            Button("Resume") { downloader.start() }.font(.subheadline.weight(.semibold))
        case .idle, .needsSpace:
            Button("Download") { downloader.start() }.font(.subheadline.weight(.semibold))
        }
    }

    @ViewBuilder
    private var downloadBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Tunables.downloadSizeText). Moryx thinks on your phone, so it needs this once.")
                .font(.subheadline).foregroundStyle(.secondary)
            if downloader.state != .done, downloader.fraction > 0 || downloader.isActive {
                ProgressView(value: downloader.fraction)
                    .tint(Palette.glacier)
                    .frame(height: Tunables.progressBarHeight)
                Text(downloader.state == .verifying ? "Checking the download…"
                     : "\(Int(downloader.fraction * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            switch downloader.state {
            case .needsSpace(let bytes):
                Text("Free up \(String(format: "%.1f", Double(bytes) / 1e9)) GB to download Moryx's brain.")
                    .font(.subheadline).foregroundStyle(.orange)
            case .failed(let message):
                Text(message).font(.subheadline).foregroundStyle(.orange)
            default:
                EmptyView()
            }
            if !downloader.isOnline, downloader.isActive || downloader.state != .done && downloader.fraction > 0 {
                Text("Waiting for a connection… the download picks up when you're back online.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if downloader.isOnCellular, downloader.state != .done {
                Text("You're on cellular — this uses \(Tunables.downloadSizeText) of data.")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var micTrailing: some View {
        switch mic.permission {
        case .granted:
            Text("Allowed ✓").font(.subheadline).foregroundStyle(Palette.glacier)
        case .denied:
            Button("Open Settings") {
                openURL(URL(string: UIApplication.openSettingsURLString)!)
            }
            .font(.subheadline)
        case .undetermined:
            Button("Allow") { Task { await mic.requestPermission() } }
                .font(.subheadline.weight(.semibold))
        }
    }

    private func card<Trailing: View, Content: View>(
        step: Int, title: String, trailing: Trailing, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(step)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.glacier)
                    .frame(width: Tunables.stepBadgeSize, height: Tunables.stepBadgeSize)
                    .background(Tunables.stepBadgeBackground, in: .circle)
                Text(title).font(.body.weight(.semibold))
                Spacer()
                trailing
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.leading, Tunables.contentIndent)
        }
        .padding(Tunables.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tunables.cardBackground, in: .rect(cornerRadius: Tunables.cardCornerRadius))
    }

    private func method(_ name: String, recommended: Bool = false, steps: [String],
                        link: (String, URL)? = nil) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(name) },
            set: { if $0 { expanded.insert(name) } else { expanded.remove(name) } }
        )) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    Text(.init("\(index + 1). \(step)"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.8))
                }
                if let link {
                    Button(link.0) { openURL(link.1) }
                        .font(.subheadline)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            HStack(spacing: 6) {
                Text(name).font(.body.weight(.medium)).foregroundStyle(.white)
                if recommended {
                    Text("Recommended").font(.caption).foregroundStyle(Palette.glacier)
                }
            }
        }
        .tint(.secondary)
        .padding(.vertical, 10)
        .overlay(alignment: .top) { Divider() }
    }
}

#Preview {
    SetupView {}
}
