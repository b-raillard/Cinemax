import CinemaxKit
import UIKit

/// The app composes the Apple TV shelf's pages as it leaves the screen, then
/// asks tvOS to load the shelf: the extension finds them ready. It can compose
/// them too, but in three seconds and in whatever little memory the system
/// gives an extension; the app has neither limit. The shelf only shows once the
/// app is gone, and what it shows has likely just changed.
///
/// No new kind of request: the extension's own, made here once per exit. The
/// pages already on disk are not made again.
@MainActor
enum ShelfPreparation {
    private static var isRunning = false

    static func begin() {
        guard !isRunning else { return }
        isRunning = true
        let work = Task { _ = await ShelfLoader.load(as: .app) }
        // Out of background time: what is composed so far is kept.
        let assertion = UIApplication.shared.beginBackgroundTask(withName: "Top Shelf") { work.cancel() }
        Task {
            await work.value
            isRunning = false
            ExtensionSessionBridge.refreshTopShelf()
            UIApplication.shared.endBackgroundTask(assertion)
        }
    }
}
