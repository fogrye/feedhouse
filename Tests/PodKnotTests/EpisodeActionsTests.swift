import Foundation
import Synchronization
import XCTest
@testable import PodKnot
import PodKnotCore

final class EpisodeActionsTests: XCTestCase {
    @MainActor
    func testMarkPlayedRemovesQueuedEpisodeAfterCommitAndUnplayDoesNotRequeueIt() async throws {
        let fixture = try await makeFixture()
        try await fixture.actions.setPlayed(fixture.episodeID, isPlayed: true)
        try await fixture.controller.flushPersistence()

        XCTAssertTrue(try XCTUnwrap(fixture.store.episode(id: fixture.episodeID)).isPlayed)
        XCTAssertTrue(fixture.player.queue.isEmpty)
        XCTAssertTrue(fixture.store.snapshot.queue.isEmpty)
        XCTAssertTrue(fixture.actions.pendingPlayedMutations.isEmpty)

        try await fixture.actions.setPlayed(fixture.episodeID, isPlayed: false)
        XCTAssertFalse(try XCTUnwrap(fixture.store.episode(id: fixture.episodeID)).isPlayed)
        XCTAssertTrue(fixture.player.queue.isEmpty)
    }

    @MainActor
    func testFailedPlayedMutationPreservesQueueAndAllowsRetry() async throws {
        let fail = Mutex(false)
        let fixture = try await makeFixture(saveHook: {
            if fail.withLock({ $0 }) { throw ActionTestError.saveFailed }
        })
        fail.withLock { $0 = true }
        do {
            try await fixture.actions.setPlayed(fixture.episodeID, isPlayed: true)
            XCTFail("Expected the persistent save failure")
        } catch LibraryStoreError.saveFailed { }

        XCTAssertFalse(try XCTUnwrap(fixture.store.episode(id: fixture.episodeID)).isPlayed)
        XCTAssertEqual(fixture.player.queue.map(\.episodeID), [fixture.episodeID])
        XCTAssertEqual(fixture.store.snapshot.queue, [fixture.episodeID])
        XCTAssertTrue(fixture.actions.pendingPlayedMutations.isEmpty)

        fail.withLock { $0 = false }
        try await fixture.actions.setPlayed(fixture.episodeID, isPlayed: true)
        try await fixture.controller.flushPersistence()
        XCTAssertTrue(try XCTUnwrap(fixture.store.episode(id: fixture.episodeID)).isPlayed)
        XCTAssertTrue(fixture.store.snapshot.queue.isEmpty)
    }

    @MainActor
    private func makeFixture(saveHook: (@Sendable () throws -> Void)? = nil) async throws -> Fixture {
        let store = try await LibraryStore.open(inMemory: true, saveHook: saveHook)
        let url = URL(string: "https://example.com/feed.xml")!
        let podcast = Podcast(requestedURL: url, effectiveURL: url, title: "Actions", episodes: [
            Episode(guid: "episode", title: "Episode", enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 100),
        ])
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            throw ActionTestError.followFailed
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        player.addToQueue(episodeID)
        try await controller.flushPersistence()
        return Fixture(store: store, controller: controller, player: player,
                       actions: EpisodeActions(library: store, player: player), episodeID: episodeID)
    }

    private struct Fixture {
        let store: LibraryStore
        let controller: PlaybackController
        let player: PlayerProxy
        let actions: EpisodeActions
        let episodeID: EpisodeID
    }
}

private enum ActionTestError: Error {
    case saveFailed
    case followFailed
}
