import SwiftUI

@main
struct MoryxApp: App {
    var body: some Scene {
        WindowGroup {
            HarnessView()
                .preferredColorScheme(.dark)
        }
    }
}
