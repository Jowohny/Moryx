import SwiftUI

@main
struct MoryxApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            HarnessView()
                .preferredColorScheme(.dark)
                .task { ModelDownloader.shared.reattach() }
        }
    }
}
