import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class PlayerProxyTests: XCTestCase {
    @MainActor
    func testPreparedFallbackIsInstalledWithCurrentIdentityBeforeAnyPlayerSurfaceReadsIt() async throws {
        let fixture = try await makeFixture()
        let controller = PlaybackController(library: fixture.store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        let prepared = try XCTUnwrap(proxy.prepared)
        XCTAssertEqual(prepared.identity, proxy.playback.identity)
        XCTAssertEqual(prepared.title, "A")
        XCTAssertEqual(prepared.podcastTitle, "Test Podcast")
        XCTAssertNil(prepared.artwork)
        XCTAssertEqual(prepared.palette, .fallback)
    }

    @MainActor
    func testPeriodicClockEventsOnlyReplaceClockProjection() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        proxy.addToQueue(fixture.b)
        let preparedRevision = try XCTUnwrap(proxy.prepared?.revision)
        let queue = proxy.queue
        let identity = try XCTUnwrap(proxy.playback.identity)
        let clockRevision = proxy.clock.revision

        engine.emitTime(24, identity: identity)

        XCTAssertEqual(proxy.clock.position, 24)
        XCTAssertGreaterThan(proxy.clock.revision, clockRevision)
        XCTAssertEqual(proxy.prepared?.revision, preparedRevision)
        XCTAssertEqual(proxy.queue, queue)
    }

    @MainActor
    func testRejectedDirectActionKeepsConfirmedProjectionsUntouched() async throws {
        let fixture = try await makeFixture()
        let controller = PlaybackController(library: fixture.store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        let playback = proxy.playback
        let queue = proxy.queue
        let clock = proxy.clock
        proxy.seek(to: .nan)

        XCTAssertEqual(proxy.actionError, .invalidSeek)
        XCTAssertEqual(proxy.playback, playback)
        XCTAssertEqual(proxy.queue, queue)
        XCTAssertEqual(proxy.clock, clock)
    }

    @MainActor
    func testProxyCommandsUseSingleControllerQueueAuthority() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        proxy.playNext(fixture.b)
        proxy.addToQueue(fixture.c)
        proxy.removeQueue(fixture.b)
        proxy.moveQueue(from: 0, to: 0)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.c])
        proxy.clearQueue()
        XCTAssertTrue(proxy.queue.isEmpty)
        XCTAssertEqual(engine.commands.filter {
            if case .replace = $0 { return true }
            return false
        }.count, 1)
    }

    @MainActor
    func testBulkCatchUpAppendKeepsExistingQueueAndPersistsOnlyNewEpisodes() async throws {
        let fixture = try await makeFixture()
        let controller = PlaybackController(library: fixture.store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        proxy.addToQueue(fixture.c)
        proxy.addToQueue([fixture.b, fixture.c, fixture.b, fixture.a])
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.c, fixture.b])

        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.session.queue, [fixture.c, fixture.b])
    }

    /// While a started episode loads, the mini player already offers Pause; its row does too, and tapping the row
    /// pauses rather than starting the load again, then resumes without a second load.
    @MainActor
    func testRowOffersPauseWhileItsEpisodeLoadsAndPausesWithoutReloading() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let downloads = try makeDownloadService(library: fixture.store, directory: try makeTemporaryDirectory())
        let rows = PodcastEpisodeRowsViewModel()
        let episode = try XCTUnwrap(fixture.store.episode(id: fixture.a))

        player.playEpisode(fixture.a)
        XCTAssertEqual(player.playback.state, .loading)
        let state = EpisodeRowPresentation(episode: episode, player: player, downloads: downloads, isQueued: false).state
        XCTAssertTrue(state.isPlaying)
        XCTAssertEqual(rows.primaryLabel(for: episode, state: state, player: player), "Pause")
        XCTAssertEqual(rows.playLabel(for: episode, player: player), "Pause")

        rows.primaryAction(for: episode, player: player)
        XCTAssertEqual(player.playback.state, .paused)
        XCTAssertEqual(engine.commands.last, .pause)

        rows.primaryAction(for: episode, player: player)
        XCTAssertEqual(engine.commands.last, .play(player.playback.rate))
        XCTAssertEqual(engine.commands.filter { if case .replace = $0 { true } else { false } }.count, 1)
        try await controller.flushPersistence()
    }

    /// A played episode stays played until its replay's listening pass is written; a tap in that window pauses the
    /// replay, as its row's Pause says, instead of starting it over.
    @MainActor
    func testReplayingPlayedEpisodePausesFromItsRow() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let rows = PodcastEpisodeRowsViewModel()
        try await EpisodeActions(library: fixture.store, player: player).setPlayed(fixture.a, isPlayed: true)

        player.playEpisode(fixture.a)
        let episode = try XCTUnwrap(fixture.store.episode(id: fixture.a))
        XCTAssertTrue(episode.isPlayed)
        XCTAssertEqual(player.playback.state, .loading)
        XCTAssertEqual(rows.playLabel(for: episode, player: player), "Pause")

        HistoryViewModel().play(episode, player: player)
        XCTAssertEqual(player.playback.state, .paused)
        try await controller.flushPersistence()
        XCTAssertEqual(player.playback.state, .paused)
        let replaces = engine.commands.compactMap { if case let .replace(_, _, _, shouldPlay) = $0 { shouldPlay } else { nil } }
        XCTAssertEqual(replaces, [false])
    }

    @MainActor
    private func makeFixture() async throws -> (store: LibraryStore, a: EpisodeID, b: EpisodeID, c: EpisodeID) {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast()
        return (store, episodes.a, episodes.b, episodes.c)
    }
}
