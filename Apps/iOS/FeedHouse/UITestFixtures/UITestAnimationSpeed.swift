#if DEBUG
import UIKit

/// UI tests wait for the app to go idle after every step, so animations dominate their run time.
/// `FEEDHOUSE_ANIMATION_SPEED` (set by UI test launches) speeds up every window's Core Animation clock;
/// a test that asserts on animation timing launches with "1".
enum UITestAnimationSpeed {
    @MainActor private static var observer: NSObjectProtocol?

    @MainActor
    static func applyIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["FEEDHOUSE_UI_TESTING"] == "1",
              let speed = environment["FEEDHOUSE_ANIMATION_SPEED"].flatMap(Float.init), speed > 1 else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main
        ) { notification in
            // Delivered on the main queue; the window never leaves it.
            nonisolated(unsafe) let window = notification.object as? UIWindow
            MainActor.assumeIsolated { window?.layer.speed = speed }
        }
    }
}
#endif
