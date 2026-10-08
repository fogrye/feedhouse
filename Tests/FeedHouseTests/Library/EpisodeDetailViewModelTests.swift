import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// The episode page's playback card: its accessibility label and the time beside it.
final class EpisodeDetailViewModelTests: XCTestCase {
    @MainActor
    func testCardCountsDownWhileUnfinishedAndShowsFullDurationOncePlayed() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast(firstDuration: 1_979)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let card = EpisodeDetailViewModel()
        func episode(_ id: EpisodeID) throws -> StoredEpisode { try XCTUnwrap(store.episode(id: id)) }

        XCTAssertEqual(card.primaryLabel(for: try episode(episodes.b), player: player), "Play Episode")
        XCTAssertEqual(card.primaryTime(for: try episode(episodes.b), player: player), "2 min")

        player.playEpisode(episodes.a)
        let identity = try XCTUnwrap(player.playback.identity)
        engine.emitPrepared(duration: 1_979, identity: identity)
        engine.emitTransport(isPlaying: true, identity: identity)
        engine.emitTime(768, identity: identity)
        XCTAssertEqual(card.primaryLabel(for: try episode(episodes.a), player: player), "Pause Episode")
        XCTAssertEqual(card.primaryTime(for: try episode(episodes.a), player: player), "21 min left")

        controller.pausePlayback()
        engine.emitTransport(isPlaying: false, identity: identity)
        XCTAssertEqual(card.primaryLabel(for: try episode(episodes.a), player: player), "Resume Episode")
        XCTAssertEqual(card.primaryTime(for: try episode(episodes.a), player: player), "21 min left")

        try await EpisodeActions(library: store, player: player).setPlayed(episodes.a, isPlayed: true)
        XCTAssertEqual(card.primaryLabel(for: try episode(episodes.a), player: player), "Play Again")
        XCTAssertEqual(card.primaryTime(for: try episode(episodes.a), player: player), "33 min")
        try await controller.flushPersistence()
    }

    /// While a started episode loads, the mini player already offers Pause; the card does too, and tapping it
    /// pauses rather than starting the load again.
    @MainActor
    func testCardOffersPauseWhileItsEpisodeLoads() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast(firstDuration: 1_979)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let card = EpisodeDetailViewModel()
        let episode = try XCTUnwrap(store.episode(id: episodes.a))

        player.playEpisode(episodes.a)
        XCTAssertEqual(player.playback.state, .loading)
        XCTAssertEqual(card.primaryLabel(for: episode, player: player), "Pause Episode")

        card.primaryAction(for: episode, player: player)
        XCTAssertEqual(player.playback.state, .paused)
        XCTAssertEqual(engine.commands.last, .pause)
        XCTAssertEqual(engine.commands.filter { if case .replace = $0 { true } else { false } }.count, 1)
        try await controller.flushPersistence()
    }
}
