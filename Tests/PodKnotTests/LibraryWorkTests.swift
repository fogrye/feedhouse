import Foundation
import PodKnotCore
import XCTest
@testable import PodKnot

/// Work a write does must not grow with the library: no full rebuilds and only the rows it touches.
final class LibraryWorkTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func podcast(_ slug: String, guids: [String]) -> Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/\(slug).xml")!,
            effectiveURL: URL(string: "https://example.com/\(slug).xml")!,
            title: slug,
            // Dates follow the guid, not the position, so prepending an episode leaves the others unchanged.
            episodes: guids.map { guid in
                let day = Int(guid.dropFirst()).map(Double.init) ?? -1
                return Episode(guid: guid, title: "Episode \(guid)",
                               enclosureURL: URL(string: "https://example.com/\(slug)/\(guid).mp3")!,
                               publicationDate: start.addingTimeInterval(-day * 86_400), duration: 600)
            }
        )
    }

    @MainActor
    private func library(episodes: Int) async throws -> (LibraryStore, FeedID) {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast("big", guids: (0..<episodes).map { "e\($0)" }))
        guard case let .followed(feedID) = outcome else { throw XCTSkip("not followed") }
        _ = try await store.follow(podcast("other", guids: (0..<episodes).map { "o\($0)" }))
        await store.resetWork()
        return (store, feedID)
    }

    @MainActor
    func testEverydayWritesPatchTheSnapshotAndReadOnlyTheirRows() async throws {
        let (store, feedID) = try await library(episodes: 400)
        let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e3"))
        let token = try XCTUnwrap(selected).token
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: token, position: 30, mediaDuration: 600, occurredAt: start, reason: .periodic
        ), metadata: PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)).value
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e7"), isPlayed: true)
        try await store.setQueue([EpisodeID(feedID: feedID, guid: "e9"), EpisodeID(feedID: feedID, guid: "e11")])
        try await store.recordDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"), relativePath: "d/e12", byteCount: 1)
        try await store.notificationsChanged(true, for: feedID)
        let work = await store.work()
        XCTAssertEqual(work.snapshotRebuilds, 0)
        // Six writes over 800 episodes: each reads a handful of rows, never a whole table.
        XCTAssertLessThan(work.episodeRowsFetched, 60)
        XCTAssertLessThan(work.savedModels, 40)
    }

    @MainActor
    func testRefreshThatAddsAnEpisodeWritesOnlyTheNewRow() async throws {
        let (store, feedID) = try await library(episodes: 300)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcast("big", guids: (0..<300).map { "e\($0)" }), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast("big", guids: ["new"] + (0..<300).map { "e\($0)" }), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        let work = await store.work()
        XCTAssertEqual(work.snapshotRebuilds, 0)
        XCTAssertLessThan(work.savedModels, 10)
    }

    /// Episodes a feed stops listing follow its current ones, keep their order and don't mix in.
    @MainActor
    func testEpisodesDroppedFromAFeedFollowItsCurrentOnes() async throws {
        let (store, feedID) = try await library(episodes: 6)
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast("big", guids: ["n0", "e0", "e1", "e2"]), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        let order = store.allEpisodes.filter { $0.id.feedID == feedID }.map(\.id.guid)
        XCTAssertEqual(order, ["n0", "e0", "e1", "e2", "e3", "e4", "e5"])
    }
}
