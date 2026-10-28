import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Up Next edits made through the same calls the queue, episode and Home surfaces make, each followed by a
/// relaunch: the reopened store and a new player must show exactly the queue the listener left, with the paused
/// current episode untouched.
final class QueueJourneyTests: XCTestCase {
    private var storeURL: URL!

    override func setUpWithError() throws {
        storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
    }

    @MainActor
    func testRemovalsAndAppendsSurviveEachRelaunch() async throws {
        var app = try await launchWithAPausedAndBCQueued()
        app.player.removeQueue(app.b)
        assertQueue(app, [app.c])
        app.player.addToQueue(app.b)
        assertQueue(app, [app.c, app.b])

        app = try await relaunch(app)
        assertQueue(app, [app.c, app.b])
        app.player.removeQueue(app.b)
        assertQueue(app, [app.c])

        app = try await relaunch(app)
        assertQueue(app, [app.c])
        try await app.controller.flushPersistence()
    }

    @MainActor
    func testRepeatedQueueEntryPointsNeverDuplicateAnEpisode() async throws {
        var app = try await launchWithAPausedAndBCQueued()
        app.player.removeQueue(app.b)
        app.player.addToQueue(app.b)
        app.player.addToQueue(app.b)
        assertQueue(app, [app.c, app.b])

        app.player.playNext(app.b)
        assertQueue(app, [app.b, app.c])
        app.player.removeQueue(app.b)
        assertQueue(app, [app.c])
        app.player.addToQueue(app.b)
        assertQueue(app, [app.c, app.b])

        app = try await relaunch(app)
        assertQueue(app, [app.c, app.b])
        XCTAssertEqual(app.store.session.queue, [app.c, app.b])
        try await app.controller.flushPersistence()
    }

    @MainActor
    func testReorderAndClearSurviveRelaunchAndKeepTheCurrentEpisode() async throws {
        var app = try await launchWithAPausedAndBCQueued()
        // The list's drop of the second row above the first; without a plan every row is in Everything else.
        let rest = app.player.queue.enumerated().map { QueueRowEntry(row: $1, index: $0) }
        QueueViewModel().moveRest(from: IndexSet(integer: 1), to: 0, rest: rest, player: app.player)
        assertQueue(app, [app.c, app.b])

        app = try await relaunch(app)
        assertQueue(app, [app.c, app.b])
        app.player.clearQueue()
        assertQueue(app, [])

        app = try await relaunch(app)
        assertQueue(app, [])
        try await app.controller.flushPersistence()
    }

    @MainActor
    func testMarkingAQueuedEpisodePlayedThenUnplayedNeverRequeuesIt() async throws {
        var app = try await launchWithAPausedAndBCQueued()
        let actions = EpisodeActions(library: app.store, player: app.player)
        try await actions.setPlayed(app.b, isPlayed: true)
        assertQueue(app, [app.c])
        try await actions.setPlayed(app.b, isPlayed: false)
        assertQueue(app, [app.c])

        app = try await relaunch(app)
        assertQueue(app, [app.c])
        XCTAssertFalse(try XCTUnwrap(app.store.episode(id: app.b)).isPlayed)
        try await app.controller.flushPersistence()
    }

    // MARK: - Helpers

    private struct App {
        let store: LibraryStore
        let engine: ManualPlaybackEngine
        let controller: PlaybackController
        let player: PlayerProxy
        let a: EpisodeID
        let b: EpisodeID
        let c: EpisodeID
    }

    /// Asserts the queue and that A is still the paused current episode.
    @MainActor
    private func assertQueue(
        _ app: App, _ expected: [EpisodeID], file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(app.player.queue.map(\.episodeID), expected, file: file, line: line)
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.a, file: file, line: line)
        XCTAssertEqual(app.player.playback.state, .paused, file: file, line: line)
    }

    @MainActor
    private func launchWithAPausedAndBCQueued() async throws -> App {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let episodes = try await store.followTestPodcast()
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        player.playEpisode(episodes.a)
        let identity = try XCTUnwrap(player.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        controller.pausePlayback()
        player.addToQueue(episodes.b)
        player.addToQueue(episodes.c)
        let app = App(store: store, engine: engine, controller: controller, player: player,
                      a: episodes.a, b: episodes.b, c: episodes.c)
        assertQueue(app, [episodes.b, episodes.c])
        return app
    }

    @MainActor
    private func relaunch(_ previous: App) async throws -> App {
        try await previous.controller.flushPersistence()
        previous.engine.eventHandler = nil
        let store = try await LibraryStore.open(storeURL: storeURL)
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let identity = try XCTUnwrap(player.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        return App(store: store, engine: engine, controller: controller, player: player,
                   a: previous.a, b: previous.b, c: previous.c)
    }
}
