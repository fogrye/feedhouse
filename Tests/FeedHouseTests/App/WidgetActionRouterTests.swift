import Foundation
@testable import FeedHouse
import XCTest

@MainActor
final class WidgetActionRouterTests: XCTestCase {
    private final class Actions: WidgetPlaybackActions {
        func widgetTogglePlayPause() {}
        func widgetPlayGroup(_ id: UUID) -> Bool { true }
    }

    /// A widget tap that launches the app runs its intent before the runtime has loaded; it has to wait, not fail.
    func testIntentWaitsForTheRuntimeInstalledAfterItStarts() async {
        let saved = WidgetActionRouter.actions
        WidgetActionRouter.actions = nil
        let actions = Actions()
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            WidgetActionRouter.actions = actions
        }
        let resolved = await WidgetActionRouter.ready(timeout: .seconds(5))
        XCTAssertTrue(resolved === actions)
        WidgetActionRouter.actions = saved
    }

    func testIntentGivesUpWhenTheRuntimeNeverLoads() async {
        let saved = WidgetActionRouter.actions
        WidgetActionRouter.actions = nil
        let resolved = await WidgetActionRouter.ready(timeout: .milliseconds(150))
        XCTAssertNil(resolved)
        WidgetActionRouter.actions = saved
    }
}
