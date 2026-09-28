import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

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
        XCTAssertEqual(fixture.store.snapshot.queue, [fixture.c, fixture.b])
    }

    @MainActor
    func testNewEpisodeCountsFollowQueueAndCurrentWithoutMovingListenedCutoff() async throws {
        let fixture = try await makeFixture()
        let store = fixture.store
        let home = HomeViewModel()
        try await store.setPlayed(fixture.c, isPlayed: true)
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[fixture.a.feedID], 2)
        XCTAssertEqual(home.newReleases(in: store).first?.count, 2)

        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.addToQueue(fixture.a)
        try await controller.flushPersistence()
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[fixture.a.feedID], 1)
        XCTAssertEqual(home.newReleases(in: store).map(\.episode.id), [fixture.b])
        XCTAssertEqual(home.newReleases(in: store).first?.count, 1)

        proxy.playEpisode(fixture.b)
        try await controller.flushPersistence()
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[fixture.a.feedID] ?? 0, 0)
        XCTAssertTrue(home.newReleases(in: store).isEmpty)

        proxy.removeQueue(fixture.a)
        try await controller.flushPersistence()
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[fixture.a.feedID], 1)
        XCTAssertEqual(home.newReleases(in: store).map(\.episode.id), [fixture.a])

        // A queued listened episode still stops the scan; older unplayed episodes stay old.
        try await store.setPlayed(fixture.a, isPlayed: true)
        try await store.setPlayed(fixture.c, isPlayed: false)
        proxy.addToQueue(fixture.a)
        try await controller.flushPersistence()
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[fixture.a.feedID] ?? 0, 0)
        XCTAssertTrue(home.newReleases(in: store).isEmpty)
    }

    @MainActor
    private func makeFixture() async throws -> (store: LibraryStore, a: EpisodeID, b: EpisodeID, c: EpisodeID) {
        let store = try await LibraryStore.open(inMemory: true)
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Test Podcast",
            episodes: [
                Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!, duration: 100),
                Episode(guid: "b", title: "B", enclosureURL: URL(string: "https://example.com/b.mp3")!, duration: 100),
                Episode(guid: "c", title: "C", enclosureURL: URL(string: "https://example.com/c.mp3")!, duration: 100),
            ]
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            throw ProxyTestError.failedToFollow
        }
        return (
            store,
            EpisodeID(feedID: feedID, guid: "a"),
            EpisodeID(feedID: feedID, guid: "b"),
            EpisodeID(feedID: feedID, guid: "c")
        )
    }
}

private enum ProxyTestError: Error {
    case failedToFollow
}
