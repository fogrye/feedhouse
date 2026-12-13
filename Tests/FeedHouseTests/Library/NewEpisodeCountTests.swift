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
    func testANeverListenedPodcastCountsEpisodesPublishedAfterItWasFollowed() async throws {
        let store = try await LibraryStore.open(inMemory: true, followDatesSince: .distantPast)
        let (feedID, day2, refreshed, podcastAfterRefresh) = try await followWithTwoEpisodes(store)
        let home = HomeViewModel()
        XCTAssertEqual(store.feedSummaries[feedID]?.new, 0)
        XCTAssertNil(store.feedSummaries[feedID]?.newestNew)
        XCTAssertEqual(store.feedSummaries[feedID]?.unlistenedRecent, [day2])
        XCTAssertNil(store.libraryList.recentUnplayedCountByFeed[feedID])
        XCTAssertTrue(home.newReleases(in: store).isEmpty)

        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcastAfterRefresh, FeedResponseMetadata()),
            at: Self.day(5), alertsAuthorized: false
        )
        XCTAssertEqual(store.feedSummaries[feedID]?.new, 1)
        XCTAssertEqual(store.feedSummaries[feedID]?.newestNew, refreshed)
        XCTAssertEqual(store.feedSummaries[feedID]?.unlistenedRecent, [refreshed])
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 1)
        XCTAssertEqual(home.newReleases(in: store).map(\.episode.id), [refreshed])
        XCTAssertEqual(home.newReleases(in: store).first?.count, 1)

        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.addToQueue(refreshed)
        try await controller.flushPersistence()
        XCTAssertEqual(store.feedSummaries[feedID]?.new, 0)
    }

    @MainActor
    func testFollowDatesAreIgnoredWithoutAFloor() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let (feedID, _, _, podcastAfterRefresh) = try await followWithTwoEpisodes(store)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcastAfterRefresh, FeedResponseMetadata()),
            at: Self.day(5), alertsAuthorized: false
        )
        XCTAssertEqual(store.feedSummaries[feedID]?.new, 0)
    }

    private static func day(_ number: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(number) * 86_400) }

    /// Follows a podcast on day 3 with episodes from day 1 and 2; returns its feed, the day 2 episode, the
    /// day 4 episode a later refresh adds, and the feed as that refresh sees it.
    @MainActor
    private func followWithTwoEpisodes(
        _ store: LibraryStore
    ) async throws -> (FeedID, day2: EpisodeID, day4: EpisodeID, refreshed: Podcast) {
        let url = URL(string: "https://example.com/dated.xml")!
        func episode(_ guid: String, day: Int) -> Episode {
            Episode(guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                    publicationDate: Self.day(day), duration: 60)
        }
        let first = [episode("d1", day: 1), episode("d2", day: 2)]
        let outcome = try await store.follow(
            Podcast(requestedURL: url, effectiveURL: url, title: "Dated", episodes: first), at: Self.day(3)
        )
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let refreshed = Podcast(requestedURL: url, effectiveURL: url, title: "Dated",
                                episodes: first + [episode("d4", day: 4)])
        return (feedID, EpisodeID(feedID: feedID, guid: "d2"), EpisodeID(feedID: feedID, guid: "d4"), refreshed)
    }

    @MainActor
    private func makeFixture() async throws -> (store: LibraryStore, a: EpisodeID, b: EpisodeID, c: EpisodeID) {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast()
        return (store, episodes.a, episodes.b, episodes.c)
    }
}
