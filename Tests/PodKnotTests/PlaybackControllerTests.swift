import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class PlaybackControllerTests: XCTestCase {
    @MainActor
    func testControllerOwnsCurrentAndUpcomingQueueAcrossDirectPlayAndCompletion() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        proxy.addToQueue(fixture.b)
        proxy.addToQueue(fixture.c)
        proxy.playNext(fixture.c)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.c, fixture.b])

        proxy.playQueued(fixture.c)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.c)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.b])

        let cIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: cIdentity)
        engine.emitEnded(position: 100, identity: cIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.b)
        XCTAssertTrue(proxy.queue.isEmpty)
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: bIdentity)
        engine.emitEnded(position: 100, identity: bIdentity)
        XCTAssertEqual(proxy.playback.state, .idle)
        XCTAssertNil(proxy.playback.identity)
        XCTAssertNil(proxy.prepared)
    }

    @MainActor
    func testStaleItemAndSeekCallbacksCannotChangeReplacementItem() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        let aIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: aIdentity)
        proxy.seek(to: 40)
        guard case let .seek(_, position: _, seekGeneration: seekGeneration) = try XCTUnwrap(engine.commands.last) else {
            return XCTFail("Expected seek command")
        }

        proxy.playEpisode(fixture.b)
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emit(.seekCompleted(aIdentity, seekGeneration: seekGeneration, position: 90, succeeded: true))
        engine.emit(.time(aIdentity, 90))
        engine.emitEnded(position: 100, identity: aIdentity)

        XCTAssertEqual(proxy.playback.identity, bIdentity)
        XCTAssertEqual(proxy.clock.identity, bIdentity)
        XCTAssertEqual(proxy.clock.position, 0)
    }

    @MainActor
    func testPreparedUnknownDurationDisablesSeeking() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: nil, identity: identity)
        XCTAssertNil(proxy.playback.duration)

        proxy.seek(to: 20)
        XCTAssertEqual(proxy.actionError, .durationUnavailable)
        XCTAssertFalse(engine.commands.contains {
            if case .seek = $0 { return true }
            return false
        })
    }

    @MainActor
    func testTransportRateRetryAndInterruptionUseConfirmedEngineEvents() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        XCTAssertEqual(proxy.playback.state, .playing)
        proxy.togglePlayPause()
        XCTAssertEqual(proxy.playback.state, .paused)
        proxy.setRate(1.5)
        XCTAssertEqual(proxy.playback.rate, 1.5)
        XCTAssertEqual(proxy.playback.state, .paused)

        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitBuffering(identity: identity)
        XCTAssertEqual(proxy.playback.state, .buffering)
        proxy.resumePlayback()
        XCTAssertEqual(proxy.playback.state, .playing)
        engine.emitBuffering(identity: identity)
        engine.emitFailure(.engine("network"), identity: identity)
        XCTAssertEqual(proxy.playback.state, .failed)
        proxy.retryPlayback()
        XCTAssertEqual(proxy.playback.state, .playing)

        engine.emitInterruptionBegan()
        XCTAssertEqual(proxy.playback.state, .paused)
        engine.emitInterruptionEnded(shouldResume: true)
        XCTAssertEqual(proxy.playback.state, .playing)
    }

    @MainActor
    func testSleepExpiryAndEndOfEpisodePauseWithoutAdvancing() throws {
        let fixture = try makeFixture()
        let clock = ManualClock()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.a)
        proxy.addToQueue(fixture.b)
        proxy.setSleepDuration(30)
        clock.now = clock.now.addingTimeInterval(30)
        controller.refreshSleepTimer()
        XCTAssertEqual(proxy.sleepTimer, .inactive)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.a)

        proxy.togglePlayPause()
        proxy.setSleepEndOfEpisode()
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        XCTAssertEqual(proxy.sleepTimer, .inactive)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.a)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.b])
    }

    @MainActor
    func testPausedRestorationAndBackgroundSavePersistFinitePlaybackState() throws {
        let fixture = try makeFixture()
        try fixture.store.setPlaybackState(
            current: fixture.a,
            position: .infinity,
            queue: [fixture.b],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        engine.emitTransport(isPlaying: false)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.a)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.rate, 1.25)
        XCTAssertEqual(proxy.clock.position, 0)
        XCTAssertEqual(proxy.playback.duration, 100)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.b])

        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitTime(42, identity: identity)
        controller.saveForBackground()
        XCTAssertEqual(fixture.store.snapshot.current, fixture.a)
        XCTAssertEqual(fixture.store.snapshot.position, 42)
        XCTAssertEqual(fixture.store.snapshot.rate, 1.25)
    }

    @MainActor
    private func makeFixture() throws -> (store: LibraryStore, a: EpisodeID, b: EpisodeID, c: EpisodeID) {
        let store = try LibraryStore(inMemory: true)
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
        guard case let .followed(feedID) = try store.follow(podcast) else {
            throw TestError.failedToFollow
        }
        return (
            store,
            EpisodeID(feedID: feedID, guid: "a"),
            EpisodeID(feedID: feedID, guid: "b"),
            EpisodeID(feedID: feedID, guid: "c")
        )
    }
}

private final class ManualClock {
    var now = Date(timeIntervalSinceReferenceDate: 1_000)
}

private enum TestError: Error {
    case failedToFollow
}
