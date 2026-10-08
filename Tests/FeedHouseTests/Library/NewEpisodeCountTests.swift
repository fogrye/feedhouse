import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// New-episode counts on the library list and Home's New Releases as episodes are queued, played and unqueued.
final class NewEpisodeCountTests: XCTestCase {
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
        let episodes = try await store.followTestPodcast()
        return (store, episodes.a, episodes.b, episodes.c)
    }
}
