import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

// swiftlint:disable:next type_body_length
final class PlaybackControllerTests: XCTestCase {
    @MainActor
    func testControllerOwnsCurrentAndUpcomingQueueAcrossDirectPlayAndCompletion() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        var mutations: [LibrarySyncMutation] = []
        fixture.store.onSyncMutation = { mutations.append($0) }
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)
        proxy.playNext(fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.thirdEpisode, fixture.secondEpisode])

        proxy.playQueued(fixture.thirdEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])

        let cIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: cIdentity)
        mutations.removeAll()
        engine.emitEnded(position: 100, identity: cIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
        XCTAssertEqual(fixture.store.episode(id: fixture.thirdEpisode)?.progress, 100)
        XCTAssertEqual(episodeActions(in: mutations), ["c:100", "b:0"])
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: bIdentity)
        mutations.removeAll()
        engine.emitEnded(position: 100, identity: bIdentity)
        XCTAssertEqual(proxy.playback.state, .idle)
        XCTAssertNil(proxy.playback.identity)
        XCTAssertNil(proxy.prepared)
        XCTAssertEqual(fixture.store.episode(id: fixture.secondEpisode)?.progress, 100)
        XCTAssertEqual(episodeActions(in: mutations), ["b:100"])
    }

    @MainActor
    func testStaleItemAndSeekCallbacksCannotChangeReplacementItem() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        var mutations: [LibrarySyncMutation] = []
        fixture.store.onSyncMutation = { mutations.append($0) }

        proxy.playEpisode(fixture.firstEpisode)
        let aIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: aIdentity)
        proxy.seek(to: 40)
        let command = try XCTUnwrap(engine.commands.last)
        guard case let .seek(_, position: _, seekGeneration: seekGeneration) = command else {
            return XCTFail("Expected seek command")
        }

        engine.emitTime(43, identity: aIdentity)
        mutations.removeAll()
        proxy.playEpisode(fixture.secondEpisode)
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emit(.seekCompleted(aIdentity, seekGeneration: seekGeneration, position: 90, succeeded: true))
        engine.emit(.time(aIdentity, 90))
        engine.emitEnded(position: 100, identity: aIdentity)

        XCTAssertEqual(proxy.playback.identity, bIdentity)
        XCTAssertEqual(proxy.clock.identity, bIdentity)
        XCTAssertEqual(proxy.clock.position, 0)
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 43)
        XCTAssertEqual(episodeActions(in: mutations), ["a:43", "b:0"])
    }

    @MainActor
    func testPreparedUnknownDurationDisablesSeeking() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.firstEpisode)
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

        proxy.playEpisode(fixture.firstEpisode)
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

        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.setSleepDuration(30)
        clock.now = clock.now.addingTimeInterval(30)
        controller.refreshSleepTimer()
        XCTAssertEqual(proxy.sleepTimer, .inactive)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)

        proxy.togglePlayPause()
        proxy.setSleepEndOfEpisode()
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        XCTAssertEqual(proxy.sleepTimer, .inactive)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
    }

    @MainActor
    func testPausedRestorationAndBackgroundSavePersistFinitePlaybackState() throws {
        let fixture = try makeFixture()
        try fixture.store.setPlaybackState(
            current: fixture.firstEpisode,
            position: .infinity,
            queue: [fixture.secondEpisode],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        engine.emitTransport(isPlaying: false)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.rate, 1.25)
        XCTAssertEqual(proxy.clock.position, 0)
        XCTAssertEqual(proxy.playback.duration, 100)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])

        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitTime(42, identity: identity)
        controller.saveForBackground()
        XCTAssertEqual(fixture.store.snapshot.current, fixture.firstEpisode)
        XCTAssertEqual(fixture.store.snapshot.position, 42)
        XCTAssertEqual(fixture.store.snapshot.rate, 1.25)
    }

    @MainActor
    func testRemotePlaybackPositionAdoptsCurrentEpisodeWithoutLocalSyncEcho() throws {
        let fixture = try makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        var mutations: [LibrarySyncMutation] = []
        fixture.store.onSyncMutation = { mutations.append($0) }

        proxy.playEpisode(fixture.firstEpisode)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        mutations.removeAll()

        try fixture.store.applyRemoteEpisodeActions([
            GPodderEpisodeAction(
                podcast: "https://example.com/feed.xml",
                episode: "https://example.com/a.mp3",
                guid: "a",
                action: "play",
                timestamp: 1,
                position: 42,
                total: 100
            )
        ])

        guard case let .seek(commandIdentity, position: commandPosition, seekGeneration: seekGeneration) =
            try XCTUnwrap(engine.commands.last) else {
            return XCTFail("Expected remote seek command")
        }
        XCTAssertEqual(commandIdentity, identity)
        XCTAssertEqual(commandPosition, 42)
        XCTAssertEqual(proxy.clock.position, 42)
        XCTAssertTrue(mutations.isEmpty)
        controller.saveForBackground()
        proxy.togglePlayPause()
        XCTAssertEqual(fixture.store.snapshot.position, 42)
        XCTAssertTrue(mutations.isEmpty)

        proxy.seek(to: 80)
        guard case let .seek(_, position: userPosition, seekGeneration: userSeekGeneration) =
            try XCTUnwrap(engine.commands.last) else {
            return XCTFail("Expected user seek command")
        }
        XCTAssertEqual(userPosition, 80)
        engine.emitSeekCompletion(position: 42, seekGeneration: seekGeneration, identity: identity)
        engine.emitSeekCompletion(position: 80, seekGeneration: userSeekGeneration, identity: identity)

        XCTAssertEqual(proxy.clock.position, 80)
        XCTAssertEqual(fixture.store.snapshot.position, 80)
        XCTAssertEqual(episodeActionPositions(in: mutations), [80])
    }

    @MainActor
    func testTimeEventsPersistAtMinuteCadenceAndBoundarySavesImmediately() throws {
        let fixture = try makeFixture()
        let clock = ManualClock()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        var mutations: [LibrarySyncMutation] = []
        fixture.store.onSyncMutation = { mutations.append($0) }

        proxy.playEpisode(fixture.firstEpisode)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        mutations.removeAll()

        clock.now = clock.now.addingTimeInterval(59)
        engine.emitTime(59, identity: identity)
        XCTAssertTrue(mutations.isEmpty)

        clock.now = clock.now.addingTimeInterval(1)
        engine.emitTime(60, identity: identity)
        XCTAssertEqual(episodeActionPositions(in: mutations), [60])

        clock.now = clock.now.addingTimeInterval(1)
        engine.emitTime(61, identity: identity)
        controller.saveForBackground()
        XCTAssertEqual(episodeActionPositions(in: mutations), [60, 61])

        engine.emitTime(62, identity: identity)
        proxy.togglePlayPause()
        proxy.seek(to: 80)
        XCTAssertEqual(episodeActionPositions(in: mutations), [60, 61, 62, 80])

        clock.now = clock.now.addingTimeInterval(59)
        engine.emitTime(81, identity: identity)
        clock.now = clock.now.addingTimeInterval(1)
        engine.emitTime(82, identity: identity)
        XCTAssertEqual(episodeActionPositions(in: mutations), [60, 61, 62, 80, 82])
        XCTAssertTrue(mutations.allSatisfy { mutation in
            guard case let .episode(action) = mutation else { return false }
            return action.action == "play"
        })
    }

    @MainActor
    private func makeFixture() throws -> Fixture {
        let store = try LibraryStore(inMemory: true)
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Test Podcast",
            episodes: [
                Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!, duration: 100),
                Episode(guid: "b", title: "B", enclosureURL: URL(string: "https://example.com/b.mp3")!, duration: 100),
                Episode(guid: "c", title: "C", enclosureURL: URL(string: "https://example.com/c.mp3")!, duration: 100)
            ]
        )
        guard case let .followed(feedID) = try store.follow(podcast) else {
            throw TestError.failedToFollow
        }
        return Fixture(
            store: store,
            firstEpisode: EpisodeID(feedID: feedID, guid: "a"),
            secondEpisode: EpisodeID(feedID: feedID, guid: "b"),
            thirdEpisode: EpisodeID(feedID: feedID, guid: "c")
        )
    }
}

private struct Fixture {
    let store: LibraryStore
    let firstEpisode: EpisodeID
    let secondEpisode: EpisodeID
    let thirdEpisode: EpisodeID
}

private final class ManualClock {
    var now = Date(timeIntervalSinceReferenceDate: 1_000)
}

private enum TestError: Error {
    case failedToFollow
}

private func episodeActionPositions(in mutations: [LibrarySyncMutation]) -> [Int] {
    mutations.compactMap { mutation in
        guard case let .episode(action) = mutation else { return nil }
        return action.position
    }
}

private func episodeActions(in mutations: [LibrarySyncMutation]) -> [String] {
    mutations.compactMap { mutation in
        guard case let .episode(action) = mutation else { return nil }
        return "\(action.guid ?? ""):\(action.position ?? 0)"
    }
}
