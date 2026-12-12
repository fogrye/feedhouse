import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Episodes of a podcast the listener previews without following play from the library like any other.
final class PreviewPlaybackTests: XCTestCase {
    private let url = URL(string: "https://example.com/preview.xml")!

    private var podcast: Podcast {
        Podcast(
            requestedURL: url, effectiveURL: url, title: "Previewed Show",
            artworkURL: URL(string: "https://example.com/art.png"),
            episodes: ["p1", "p2"].map { guid in
                Episode(guid: guid, title: guid.uppercased(),
                        enclosureURL: URL(string: "https://example.com/\(guid).mp3")!, duration: 100)
            }
        )
    }

    @MainActor
    func testAPreviewedEpisodePlaysWithItsPodcastWithoutFollowingIt() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        let feedID = try await store.storePreview(podcast)
        player.playEpisode(EpisodeID(feedID: feedID, guid: "p1"))

        XCTAssertEqual(player.playback.identity?.episodeID, EpisodeID(feedID: feedID, guid: "p1"))
        XCTAssertEqual(player.prepared?.podcastTitle, "Previewed Show")
        XCTAssertEqual(player.prepared?.artworkURL, URL(string: "https://example.com/art.png"))
        XCTAssertNil(store.podcast(feedID: feedID), "a preview isn't followed")
        XCTAssertTrue(store.libraryList.podcasts.isEmpty)
        let again = try await store.storePreview(podcast)
        XCTAssertEqual(again, feedID, "previewing again reuses the stored podcast")
    }

    @MainActor
    func testFollowingAPreviewedPodcastKeepsWhatWasListenedTo() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feedID = try await store.storePreview(podcast)
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "p2"), isPlayed: true)

        let outcome = try await store.follow(podcast)

        XCTAssertEqual(outcome, .followed(feedID))
        XCTAssertEqual(store.podcast(feedID: feedID)?.title, "Previewed Show")
        XCTAssertNil(store.unfollowedPodcasts[feedID])
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: feedID, guid: "p2"))?.isPlayed, true)
    }

    @MainActor
    func testPreviewingAFollowedPodcastChangesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)

        let previewed = try await store.storePreview(podcast)
        XCTAssertEqual(previewed, feedID)
        XCTAssertNotNil(store.podcast(feedID: feedID))
    }
}
