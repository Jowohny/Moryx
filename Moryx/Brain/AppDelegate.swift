import UIKit

/// Only here so iOS can hand back the background download session after relaunching the app.
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Call when the background session has delivered all its events.
    static var backgroundCompletion: (() -> Void)?

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Self.backgroundCompletion = completionHandler
        ModelDownloader.shared.reattach()
    }
}
