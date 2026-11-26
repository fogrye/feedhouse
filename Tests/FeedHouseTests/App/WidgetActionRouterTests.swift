import Foundation
@testable import FeedHouse
import FeedHouseCore
import XCTest

@MainActor
final class WidgetActionRouterTests: XCTestCase {
    private final class Actions: WidgetPlaybackActions {
        func widgetSetPlaying(_ playing: Bool) {}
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

@MainActor
final class WidgetBridgeTests: XCTestCase {
    /// A Mac delivers each widget click to the iPhone twice, about 50 ms apart (device run). The button sends the
    /// state it offers, so the copy must change nothing; a toggle started the episode and the copy paused it again.
    func testAClickDeliveredTwicePlaysOnceAndPausesOnce() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/widget.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Widget",
            episodes: [Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!,
                               duration: 600)]
        ))
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        let groups = GroupLibrary(defaults: try makeIsolatedDefaults())
        let bridge = WidgetBridge(
            controller: controller, planner: UpNextPlanner(groups: groups, library: library), groups: groups,
            library: library, artworkStore: ArtworkStore(), pushComplication: { _ in false }
        )
        controller.playEpisode(EpisodeID(feedID: outcome.feedID, guid: "a"))
        controller.pausePlayback()
        XCTAssertEqual(controller.projection.playback.state, .paused)

        bridge.widgetSetPlaying(true)
        bridge.widgetSetPlaying(true)
        XCTAssertTrue([.loading, .buffering, .playing].contains(controller.projection.playback.state))

        bridge.widgetSetPlaying(false)
        bridge.widgetSetPlaying(false)
        XCTAssertEqual(controller.projection.playback.state, .paused)
    }
}
