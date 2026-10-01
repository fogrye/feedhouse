import Foundation
import Synchronization
import XCTest
@testable import PodKnot
import PodKnotCore
import SwiftUI

// swiftlint:disable:next type_body_length
final class PlaybackControllerTests: XCTestCase {
    @MainActor
    func testControllerOwnsCurrentAndUpcomingQueueAcrossDirectPlayAndCompletion() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)
        proxy.playNext(fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.thirdEpisode, fixture.secondEpisode])

        proxy.playQueued(fixture.thirdEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode, fixture.secondEpisode])

        let cIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: cIdentity)
        engine.emitEnded(position: 100, identity: cIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
        let aIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: aIdentity)
        engine.emitEnded(position: 100, identity: aIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: bIdentity)
        engine.emitEnded(position: 100, identity: bIdentity)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.thirdEpisode)?.progress, 100)
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 100)
        XCTAssertEqual(fixture.store.episode(id: fixture.secondEpisode)?.progress, 100)
        XCTAssertEqual(proxy.playback.state, .idle)
        XCTAssertNil(proxy.playback.identity)
        XCTAssertNil(proxy.prepared)
    }

    @MainActor
    func testPlayQueuedKeepsInterruptedEpisodeFirstAndResumesIt() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        let firstIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: firstIdentity)
        engine.emitTime(37, identity: firstIdentity)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)

        proxy.playQueued(fixture.thirdEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode, fixture.secondEpisode])

        let thirdIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: thirdIdentity)
        engine.emitEnded(position: 100, identity: thirdIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.clock.position, 37)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 37)
    }

    @MainActor
    func testPlayingQueuedEpisodePreservesCurrentWithoutAnActualEnd() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(94)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)

        proxy.playQueued(fixture.thirdEpisode)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode, fixture.secondEpisode])
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 94)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
    }

    @MainActor
    func testDirectPlayOfQueuedEpisodeAlsoPreservesCurrentButUnqueuedPlayDoesNot() async throws {
        let fixture = try await makeFixture()
        let controller = PlaybackController(library: fixture.store, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)

        proxy.playEpisode(fixture.secondEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode])
        proxy.playEpisode(fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode])
    }

    @MainActor
    func testChapterStartOnNoncurrentEpisodeWinsSelectionAndSurvivesRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let fixture = try await makeFixture(storeURL: storeURL)
        try await seedPlayback(fixture.firstEpisode, position: 12, in: fixture.store)
        try await seedPlayback(fixture.secondEpisode, position: 12, in: fixture.store)

        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode, startingAt: 46)
        let identity = try XCTUnwrap(proxy.playback.identity)
        XCTAssertEqual(proxy.clock.position, 46)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.current, fixture.firstEpisode)
        XCTAssertEqual(fixture.store.snapshot.position, 46)
        XCTAssertFalse(engine.commands.contains {
            if case .seek(identity, position: 12, seekGeneration: _) = $0 { return true }
            return false
        })

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let restoredEngine = ManualPlaybackEngine(automaticallyPrepare: false)
        let restored = PlaybackController(library: reopened, engine: restoredEngine)
        XCTAssertEqual(restored.projection.playback.identity?.episodeID, identity.episodeID)
        XCTAssertEqual(restored.projection.clock.position, 46)
        XCTAssertTrue(restoredEngine.commands.contains {
            if case .replace(_, position: 46, rate: _, shouldPlay: false) = $0 { return true }
            return false
        })
    }

    @MainActor
    func testActiveEpisodeIDOnlyDuringActiveTransportStates() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        XCTAssertNil(controller.activeEpisodeID)
        controller.playEpisode(fixture.firstEpisode)
        XCTAssertEqual(controller.activeEpisodeID, fixture.firstEpisode)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: false)
        XCTAssertNil(controller.activeEpisodeID)
        engine.emitBuffering(identity: identity)
        XCTAssertNil(controller.activeEpisodeID)
        controller.resumePlayback()
        engine.emitBuffering(identity: identity)
        XCTAssertEqual(controller.activeEpisodeID, fixture.firstEpisode)
        engine.emitTransport(isPlaying: false)
        XCTAssertNil(controller.activeEpisodeID)
    }

    @MainActor
    func testPlaybackBoundariesPersistBeforeCallback() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        var boundaryCount = 0
        controller.bindPlaybackBoundary {
            boundaryCount += 1
        }
        controller.playEpisode(fixture.firstEpisode)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        controller.seek(to: 40)
        let command = try XCTUnwrap(engine.commands.last)
        guard case let .seek(_, position: _, seekGeneration: generation) = command else {
            return XCTFail("Expected seek command")
        }
        engine.emitSeekCompletion(position: 40, seekGeneration: generation, identity: identity)
        controller.pausePlayback()
        controller.saveForBackground()
        try await controller.flushPersistence()
        XCTAssertGreaterThan(boundaryCount, 0)
        XCTAssertEqual(fixture.store.snapshot.position, 40)
    }

    @MainActor
    func testPausedResumeKeepsLocalPositionWhenRemoteCheckpointChanges() async throws {
        let fixture = try await makeFixture()
        try await configureTestBaseline(in: fixture.store)
        try await seedPlayback(fixture.firstEpisode, position: 12, in: fixture.store)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        var boundaryCount = 0
        controller.bindPlaybackBoundary { boundaryCount += 1 }
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: false, identity: identity)
        controller.pausePlayback()

        let remoteAction = GPodderEpisodeAction(
            podcast: "https://example.com/feed.xml",
            episode: "https://example.com/a.mp3",
            guid: "a",
            action: "play",
            timestamp: 99,
            position: 30,
            total: 100
        )
        try await commitRemoteActions(
            in: fixture.store,
            [remoteAction],
            cursor: 99,
            pulledAt: Date(timeIntervalSince1970: 99),
            activeEpisodeID: nil
        )
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 30)
        XCTAssertEqual(controller.projection.clock.position, 12)

        controller.resumePlayback()
        XCTAssertEqual(engine.commands.last, .play(1))
        XCTAssertEqual(controller.projection.clock.position, 12)
        XCTAssertEqual(controller.projection.playback.state, .playing)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 12)
        XCTAssertEqual(boundaryCount, 1)

        engine.emitTime(13, identity: identity)
        controller.pausePlayback()
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 13)
    }

    @MainActor
    func testBackgroundSaveWhilePlayingPersistsTheEnginePosition() async throws {
        let fixture = try await makeFixture()
        try await seedPlayback(fixture.firstEpisode, position: 12, in: fixture.store)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTime(12, identity: identity)
        engine.emitTransport(isPlaying: false, identity: identity)
        engine.setCurrentPositionForTesting(40)

        controller.resumePlayback()
        XCTAssertEqual(controller.projection.playback.state, .playing)
        try await controller.saveAndFlushForBackground()

        XCTAssertEqual(fixture.store.snapshot.position, 40)
    }

    @MainActor
    func testResumeRewindsOnlyAfterThirtyMinutesAndPersistsTheNewPosition() async throws {
        let fixture = try await makeFixture()
        let clock = ManualClock()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        controller.playEpisode(fixture.firstEpisode)
        engine.emitTime(90)
        controller.pausePlayback()
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.pausedAt, clock.now)

        clock.now.addTimeInterval(30 * 60 - 1)
        controller.resumePlayback()
        XCTAssertEqual(engine.commands.last, .play(1))
        XCTAssertEqual(controller.projection.clock.position, 90)
        controller.pausePlayback()

        clock.now.addTimeInterval(30 * 60)
        controller.resumePlayback()
        let resumeCommand = try XCTUnwrap(engine.commands.last(where: {
            if case .seek = $0 { true } else { false }
        }))
        guard case let .seek(_, target, _) = resumeCommand else {
            return XCTFail("Expected a resume seek after thirty minutes")
        }
        XCTAssertEqual(target, 75)
        XCTAssertEqual(controller.projection.clock.position, 75)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 75)
        XCTAssertNil(fixture.store.snapshot.pausedAt)
    }

    @MainActor
    func testLongPauseNearStartClampsResumeToZero() async throws {
        let fixture = try await makeFixture()
        let clock = ManualClock()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        controller.playEpisode(fixture.firstEpisode)
        engine.emitTime(8)
        controller.pausePlayback()
        clock.now.addTimeInterval(30 * 60)
        controller.resumePlayback()
        XCTAssertEqual(controller.projection.clock.position, 0)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 0)
    }

    @MainActor
    func testLongPauseAfterRelaunchResumesFromDurableLocalPosition() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let fixture = try await makeFixture(storeURL: storeURL)
        let clock = ManualClock()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        controller.playEpisode(fixture.firstEpisode)
        engine.emitTime(90)
        controller.pausePlayback()
        try await controller.flushPersistence()

        clock.now.addTimeInterval(30 * 60)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.snapshot.pausedAt, Date(timeIntervalSinceReferenceDate: 1_000))
        let restoredEngine = ManualPlaybackEngine()
        let restored = PlaybackController(library: reopened, engine: restoredEngine, now: { clock.now })
        XCTAssertEqual(restored.projection.clock.position, 90)
        restored.resumePlayback()
        XCTAssertEqual(restored.projection.clock.position, 75)
        try await restored.flushPersistence()
        XCTAssertEqual(reopened.episode(id: fixture.firstEpisode)?.progress, 75)
    }

    @MainActor
    func testPausedUserSeekSurvivesRemoteProgressOnResume() async throws {
        let fixture = try await makeFixture()
        try await configureTestBaseline(in: fixture.store)
        try await seedPlayback(fixture.firstEpisode, position: 12, in: fixture.store)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let clock = ManualClock()
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: false, identity: identity)
        controller.resumePlayback()
        controller.pausePlayback()
        try await commitRemoteActions(
            in: fixture.store,
            [GPodderEpisodeAction(
                podcast: "https://example.com/feed.xml",
                episode: "https://example.com/a.mp3",
                guid: "a",
                action: "play",
                timestamp: 99,
                position: 30,
                total: 100
            )],
            cursor: 99,
            pulledAt: Date(timeIntervalSince1970: 99),
            activeEpisodeID: nil
        )

        controller.seek(to: 55)
        let userSeek = try XCTUnwrap(engine.commands.last)
        guard case let .seek(_, position: _, seekGeneration: generation) = userSeek else {
            return XCTFail("Expected user seek")
        }
        engine.emitSeekCompletion(position: 55, seekGeneration: generation, identity: identity)
        let seekCount = engine.commands.filter { if case .seek = $0 { true } else { false } }.count
        clock.now.addTimeInterval(30 * 60)
        controller.resumePlayback()

        XCTAssertEqual(engine.commands.filter { if case .seek = $0 { true } else { false } }.count, seekCount)
        XCTAssertEqual(engine.commands.last, .play(1))
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 55)
    }

    @MainActor
    func testEpisodeChangeAndCompletionEmitPersistedBoundaries() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        var boundaryCount = 0
        controller.bindPlaybackBoundary { boundaryCount += 1 }
        controller.playEpisode(fixture.firstEpisode)
        controller.playEpisode(fixture.secondEpisode)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        try await controller.flushPersistence()
        XCTAssertGreaterThanOrEqual(boundaryCount, 2)
        XCTAssertEqual(fixture.store.episode(id: fixture.secondEpisode)?.progress, 100)
    }

    @MainActor
    func testStaleItemAndSeekCallbacksCannotChangeReplacementItem() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.firstEpisode)
        let aIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: aIdentity)
        proxy.seek(to: 40)
        let command = try XCTUnwrap(engine.commands.last)
        guard case let .seek(_, position: _, seekGeneration: seekGeneration) = command else {
            return XCTFail("Expected seek command")
        }

        engine.emitTime(43, identity: aIdentity)
        proxy.playEpisode(fixture.secondEpisode)
        let bIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emit(.seekCompleted(aIdentity, seekGeneration: seekGeneration, position: 90, succeeded: true))
        engine.emit(.time(aIdentity, 90))
        engine.emitEnded(position: 100, identity: aIdentity)

        XCTAssertEqual(proxy.playback.identity, bIdentity)
        XCTAssertEqual(proxy.clock.identity, bIdentity)
        XCTAssertEqual(proxy.clock.position, 0)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 43)
    }

    @MainActor
    func testPreparedUnknownDurationDisablesSeeking() async throws {
        let fixture = try await makeFixture(firstDuration: nil)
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
    func testTransportRateRetryAndInterruptionUseConfirmedEngineEvents() async throws {
        let fixture = try await makeFixture()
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
        XCTAssertEqual(proxy.playback.state, .paused)
        proxy.resumePlayback()
        XCTAssertEqual(proxy.playback.state, .playing)
        engine.emitBuffering(identity: identity)
        XCTAssertEqual(proxy.playback.state, .buffering)
        engine.emitTransport(isPlaying: true, identity: identity)
        XCTAssertEqual(proxy.playback.state, .buffering)
        engine.emitBuffering(false, identity: identity)
        XCTAssertEqual(proxy.playback.state, .playing)
        engine.emitBuffering(identity: identity)
        proxy.togglePlayPause()
        XCTAssertEqual(proxy.playback.state, .paused)
        engine.emitBuffering(false, identity: identity)
        XCTAssertEqual(proxy.playback.state, .paused)
        proxy.resumePlayback()
        engine.emitBuffering(identity: identity)
        engine.emitFailure(.engine("network"), identity: identity)
        engine.emitBuffering(false, identity: identity)
        XCTAssertEqual(proxy.playback.state, .failed)
        proxy.retryPlayback()
        XCTAssertEqual(proxy.playback.state, .playing)

        engine.emitInterruptionBegan()
        XCTAssertEqual(proxy.playback.state, .paused)
        engine.emitInterruptionEnded(shouldResume: true)
        XCTAssertEqual(proxy.playback.state, .playing)
    }

    @MainActor
    func testSleepExpiryAndEndOfEpisodePauseWithoutAdvancing() async throws {
        let fixture = try await makeFixture()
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
    func testPlayAfterSleepStopsAtEndAdvancesQueueInsteadOfUsingServerPosition() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.setSleepEndOfEpisode()
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        try await controller.flushPersistence()
        XCTAssertTrue(fixture.store.snapshot.didReachEnd)

        proxy.resumePlayback()

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
        XCTAssertEqual(proxy.playback.state, .playing)
        XCTAssertFalse(engine.commands.contains { if case .seek(identity, _, _) = $0 { true } else { false } })
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 100)
    }

    @MainActor
    func testForwardWhilePausedNearEndDoesNotAdvanceWithoutActualEnd() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(99.4)
        proxy.togglePlayPause()

        proxy.skipForward()

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
        try await controller.flushPersistence()
        XCTAssertFalse(fixture.store.snapshot.didReachEnd)
    }

    @MainActor
    func testEndOfMediaWithOverstatedDurationDoesNotLeaveRemainingTime() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.setSleepEndOfEpisode()
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 3_300, identity: identity)
        engine.emitEnded(position: 3_263, identity: identity)

        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.duration, 3_263)
        XCTAssertEqual(proxy.clock.position, 3_263)
    }

    @MainActor
    func testActualMediaEndAdvancesQueueDespiteOverstatedDuration() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 80, identity: identity)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 80)
    }

    @MainActor
    func testEndOfChapterStopsAtBoundaryWithoutAdvancingQueue() async throws {
        let fixture = try await makeFixture(chapters: [
            Chapter(title: "Intro", startTime: 0),
            Chapter(title: "Part two", startTime: 40)
        ])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        proxy.setSleepEndOfChapter()
        XCTAssertEqual(proxy.sleepTimer, .endOfChapter(identity, end: 40, total: 40))

        engine.emitTime(39, identity: identity)
        XCTAssertEqual(proxy.playback.state, .playing)
        engine.emitTime(40, identity: identity)
        XCTAssertEqual(proxy.sleepTimer, .inactive)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.playback.identity, identity)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
    }

    @MainActor
    func testMoonPhaseKeepsDiskFixedWhileLeftIlluminationWanes() {
        let bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        let full = MoonPhase(fullness: 1).path(in: bounds).cgPath
        let gibbous = MoonPhase(fullness: 0.75).path(in: bounds).cgPath
        let quarter = MoonPhase(fullness: 0.5).path(in: bounds).cgPath
        let crescent = MoonPhase(fullness: 0.1).path(in: bounds).cgPath
        let new = MoonPhase(fullness: 0).path(in: bounds).cgPath
        XCTAssertTrue(full.contains(CGPoint(x: 18, y: 10)))
        XCTAssertTrue(gibbous.contains(CGPoint(x: 14, y: 10)))
        XCTAssertFalse(gibbous.contains(CGPoint(x: 16, y: 10)))
        XCTAssertTrue(quarter.contains(CGPoint(x: 9, y: 10)))
        XCTAssertFalse(quarter.contains(CGPoint(x: 11, y: 10)))
        XCTAssertTrue(crescent.contains(CGPoint(x: 1, y: 10)))
        XCTAssertFalse(crescent.contains(CGPoint(x: 3, y: 10)))
        XCTAssertFalse(new.contains(CGPoint(x: 0.1, y: 10)))
    }

    @MainActor
    func testPausedRestorationAndBackgroundSavePersistFinitePlaybackState() async throws {
        let fixture = try await makeFixture()
        _ = try await fixture.store.selectPlaybackEpisode(fixture.firstEpisode)
        let metadata = PlaybackSessionMetadata(
            queue: [fixture.secondEpisode],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        try await fixture.store.enqueuePlaybackMetadata(metadata).value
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
    }
    @MainActor
    func testTimeEventsPersistAtMinuteCadenceAndBoundarySavesImmediately() async throws {
        let fixture = try await makeFixture()
        let clock = ManualClock()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())

        proxy.playEpisode(fixture.firstEpisode)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: true, identity: identity)
        clock.now = clock.now.addingTimeInterval(60)
        engine.emitTime(60, identity: identity)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 60)
        clock.now = clock.now.addingTimeInterval(1)
        engine.emitTime(61, identity: identity)
        try await controller.flushPersistence()
        XCTAssertEqual(proxy.clock.position, 61)
        XCTAssertEqual(fixture.store.snapshot.position, 60)
        controller.saveForBackground()
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 61)
    }

    @MainActor
    func testCompletionTransitionsImmediatelyWhileDatabaseSaveIsBlocked() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let gate = BoundedSaveGate()
        let fixture = try await makeFixture(storeURL: storeURL, saveHook: { try gate.intercept() })
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        try await controller.flushPersistence()
        let firstIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: firstIdentity)
        try await controller.flushPersistence()

        gate.arm()
        engine.emitEnded(position: 100, identity: firstIdentity)
        defer { gate.release() }
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)
        XCTAssertTrue(gate.isBlocked)
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 0)
        gate.release()

        try await controller.flushPersistence()
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: fixture.firstEpisode)?.progress, 100)
        XCTAssertEqual(reopened.snapshot.current, fixture.secondEpisode)
        XCTAssertTrue(reopened.snapshot.queue.isEmpty)
    }

    @MainActor
    func testFailedPeriodicSaveCanRetryAndFailedBoundaryFlushCannotSucceed() async throws {
        let failNextSave = Mutex(false)
        let fixture = try await makeFixture(saveHook: {
            let shouldFail = failNextSave.withLock { value in
                defer { value = false }
                return value
            }
            if shouldFail { throw TestError.requestedSaveFailure }
        })
        let clock = ManualClock()
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine, now: { clock.now })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        try await controller.flushPersistence()
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: true, identity: identity)
        try await controller.flushPersistence()

        clock.now = clock.now.addingTimeInterval(60)
        failNextSave.withLock { $0 = true }
        engine.emitTime(60, identity: identity)
        do {
            try await controller.flushPersistence()
            XCTFail("A failed periodic save must be reported")
        } catch {
            XCTAssertEqual(error as? LibraryStoreError, .saveFailed)
        }
        XCTAssertEqual(fixture.store.snapshot.position, 0)

        clock.now = clock.now.addingTimeInterval(1)
        engine.emitTime(61, identity: identity)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 0, "A failed save must not trigger a retry on every tick")
        clock.now = clock.now.addingTimeInterval(59)
        engine.emitTime(62, identity: identity)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 62)

        var boundaries = 0
        controller.bindPlaybackBoundary { boundaries += 1 }
        failNextSave.withLock { $0 = true }
        controller.saveForBackground()
        XCTAssertEqual(boundaries, 1)
        do {
            try await controller.flushPersistence()
            XCTFail("A failed boundary must not report a successful persistence barrier")
        } catch {
            XCTAssertEqual(error as? LibraryStoreError, .saveFailed)
        }
        controller.saveForBackground()
        try await controller.flushPersistence()
    }

    @MainActor
    func testReplayWaitsForDurableNewPassBeforeEngineStarts() async throws {
        let gate = BoundedSaveGate()
        let fixture = try await makeFixture(saveHook: { try gate.intercept() })
        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)

        gate.arm()
        controller.playEpisode(fixture.firstEpisode)
        defer { gate.release() }
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)
        XCTAssertFalse(engine.commands.contains {
            if case .replace = $0 { return true }
            return false
        })
        gate.release()
        try await controller.flushPersistence()
        XCTAssertTrue(engine.commands.contains {
            if case .replace = $0 { return true }
            return false
        })
        XCTAssertFalse(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
    }

    @MainActor
    func testChapterStartDuringPlayedReplaySurvivesDeferredItemReplacement() async throws {
        let fixture = try await makeFixture()
        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode, startingAt: 64)

        XCTAssertEqual(controller.projection.clock.position, 64)
        XCTAssertFalse(engine.commands.contains {
            if case .replace = $0 { return true }
            return false
        })
        try await controller.flushPersistence()
        XCTAssertTrue(engine.commands.contains {
            if case .replace(_, position: 64, rate: _, shouldPlay: true) = $0 { return true }
            return false
        })
        XCTAssertEqual(fixture.store.snapshot.position, 64)
        XCTAssertFalse(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
    }

    @MainActor
    func testImmediateReplayAfterEndWaitsForEndedCheckpointAndNewPass() async throws {
        let fixture = try await makeFixture(firstDuration: nil)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        controller.setSleepEndOfEpisode()
        engine.emitEnded(position: nil)
        controller.playEpisode(fixture.firstEpisode)
        XCTAssertEqual(engine.commands.filter {
            if case .replace = $0 { return true }
            return false
        }.count, 1)
        try await controller.flushPersistence()
        XCTAssertEqual(engine.commands.filter {
            if case .replace = $0 { return true }
            return false
        }.count, 2)
        XCTAssertFalse(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
        XCTAssertFalse(fixture.store.snapshot.didReachEnd)
    }

    @MainActor
    func testFailedReplayNeverStartsOldPass() async throws {
        let failNextSave = Mutex(false)
        let fixture = try await makeFixture(saveHook: {
            let shouldFail = failNextSave.withLock { value in
                defer { value = false }
                return value
            }
            if shouldFail { throw TestError.requestedSaveFailure }
        })
        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        failNextSave.withLock { $0 = true }
        controller.playEpisode(fixture.firstEpisode)
        do {
            try await controller.flushPersistence()
            XCTFail("A failed pass save must prevent playback")
        } catch {
            XCTAssertEqual(error as? LibraryStoreError, .saveFailed)
        }
        XCTAssertFalse(engine.commands.contains {
            if case .replace = $0 { return true }
            return false
        })
        XCTAssertEqual(controller.projection.playback.state, .failed)
        XCTAssertTrue(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
    }

    @MainActor
    func testActiveRemoteHighWaterSurvivesSmallerEngineCheckpointAndRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let fixture = try await makeFixture(storeURL: storeURL)
        try await configureTestBaseline(in: fixture.store)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(40)
        try await controller.flushPersistence()
        try await commitRemoteActions(
            in: fixture.store,
            [GPodderEpisodeAction(
                podcast: "https://example.com/feed.xml",
                episode: "https://example.com/a.mp3", guid: "a",
                action: "play", timestamp: 99, position: 70, total: 100
            )],
            cursor: 99,
            pulledAt: Date(timeIntervalSince1970: 99),
            activeEpisodeID: fixture.firstEpisode
        )
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 70)
        engine.emitTime(50)
        try await controller.saveAndFlushForBackground()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 70)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: fixture.firstEpisode)?.progress, 70)
    }

    @MainActor
    func testRateMetadataCannotRewindExplicitCompletion() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(40)
        controller.pausePlayback()
        try await controller.flushPersistence()
        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)
        let committedPosition = try XCTUnwrap(fixture.store.episode(id: fixture.firstEpisode)).progress
        controller.setRate(1.5)
        try await controller.flushPersistence()
        let afterRate = try XCTUnwrap(fixture.store.episode(id: fixture.firstEpisode))
        XCTAssertEqual(afterRate.progress, committedPosition)
        XCTAssertTrue(afterRate.isPlayed)
    }

    @MainActor
    func testSwitchPersistsExactSubminuteResumeAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let fixture = try await makeFixture(storeURL: storeURL)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(61)
        try await controller.flushPersistence()
        engine.emitTime(89)
        controller.playEpisode(fixture.secondEpisode)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 89)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: fixture.firstEpisode)?.progress, 89)
    }

    @MainActor
    func testUnknownDurationNaturalEndCompletesAndAdvancesQueue() async throws {
        let fixture = try await makeFixture(firstDuration: nil)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        controller.addToQueue(fixture.secondEpisode)
        engine.emitPrepared(duration: nil)
        engine.emitEnded(position: nil)
        XCTAssertEqual(controller.projection.playback.identity?.episodeID, fixture.secondEpisode)
        try await controller.flushPersistence()
        XCTAssertTrue(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
        XCTAssertNil(fixture.store.episode(id: fixture.firstEpisode)?.duration)
    }

    @MainActor
    func testUnknownDurationEndRestoresPausedQueueAdvanceAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let fixture = try await makeFixture(storeURL: storeURL, firstDuration: nil)
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        controller.addToQueue(fixture.secondEpisode)
        controller.setSleepEndOfEpisode()
        engine.emitEnded(position: nil)
        try await controller.flushPersistence()
        XCTAssertTrue(fixture.store.snapshot.didReachEnd)

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let restored = PlaybackController(library: reopened, engine: ManualPlaybackEngine())
        XCTAssertEqual(restored.projection.playback.identity?.episodeID, fixture.firstEpisode)
        restored.resumePlayback()
        XCTAssertEqual(restored.projection.playback.identity?.episodeID, fixture.secondEpisode)
        try await restored.flushPersistence()
    }

    @MainActor
    func testResetInvalidatesOldCheckpointAndIgnoresOldClockUntilSeekCompletes() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine(automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        controller.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(40)
        controller.pausePlayback()
        try await controller.flushPersistence()
        let before = try XCTUnwrap(fixture.store.episode(id: fixture.firstEpisode))
        let oldToken = PlaybackSessionToken(
            episodeID: fixture.firstEpisode,
            sessionRevision: fixture.store.snapshot.sessionRevision,
            controlRevision: before.controlRevision,
            passID: before.listening.passID
        )
        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: false)
        engine.emitTime(90)
        let metadata = PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)
        try await fixture.store.enqueuePlaybackCheckpoint(
            PlaybackCheckpoint(
                token: oldToken, position: 90, mediaDuration: 100,
                occurredAt: Date(), reason: .periodic
            ),
            metadata: metadata
        ).value
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 0)
        XCTAssertEqual(controller.projection.clock.position, 0)
        XCTAssertFalse(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
    }

    @MainActor
    func testMarkingCurrentPlayedAdvancesQueueLikeActualEnd() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(40)

        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.thirdEpisode])
        XCTAssertTrue(engine.commands.contains {
            if case .replace(_, position: _, rate: _, shouldPlay: true) = $0 { return true }
            return false
        })
        try await controller.flushPersistence()
        XCTAssertTrue(fixture.store.episode(id: fixture.firstEpisode)?.isPlayed == true)
    }

    @MainActor
    func testMarkingPausedCurrentPlayedLoadsNextPausedAndStopsAtQueueEnd() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        proxy.addToQueue(fixture.secondEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(40)
        controller.pausePlayback()
        try await controller.flushPersistence()

        try await fixture.store.setPlayed(fixture.firstEpisode, isPlayed: true)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(engine.commands.contains {
            if case .replace(_, position: _, rate: _, shouldPlay: false) = $0 { return true }
            return false
        })

        try await fixture.store.setPlayed(fixture.secondEpisode, isPlayed: true)

        XCTAssertNil(proxy.playback.identity)
        XCTAssertEqual(proxy.playback.state, .idle)
    }

    @MainActor
    private func configureTestBaseline(in store: LibraryStore) async throws {
        let generation = UUID()
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!,
                username: "user",
                deviceID: "phone"
            ),
            generation: generation,
            credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: GPodderServerKind.standard.rawValue,
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil,
            at: Date(timeIntervalSince1970: 1)
        )
    }

    @MainActor
    private func seedPlayback(_ episodeID: EpisodeID, position: TimeInterval, in store: LibraryStore) async throws {
        guard let selection = try await store.selectPlaybackEpisode(episodeID) else {
            throw TestError.failedToFollow
        }
        let metadata = PlaybackSessionMetadata(
            queue: store.snapshot.queue,
            rate: store.snapshot.rate,
            sleepDeadline: store.snapshot.sleepDeadline,
            sleepEndEpisode: store.snapshot.sleepEndEpisode
        )
        try await store.enqueuePlaybackCheckpoint(
            PlaybackCheckpoint(
                token: selection.token,
                position: position,
                mediaDuration: nil,
                occurredAt: Date(),
                reason: .pause
            ),
            metadata: metadata
        ).value
    }

    @MainActor
    func testPlayingAnotherEpisodeReplacesTheCurrentOneByDefault() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        let firstIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: firstIdentity)
        engine.emitTime(37, identity: firstIdentity)
        proxy.addToQueue(fixture.thirdEpisode)

        proxy.playEpisode(fixture.secondEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.thirdEpisode])
    }

    @MainActor
    func testPlayingAnotherEpisodeQueuesTheInterruptedOneFirstWhenChosen() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, keepsInterruptedEpisode: { true })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        let firstIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: firstIdentity)
        engine.emitTime(37, identity: firstIdentity)
        proxy.addToQueue(fixture.thirdEpisode)

        proxy.playEpisode(fixture.secondEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.firstEpisode, fixture.thirdEpisode])

        let secondIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: secondIdentity)
        engine.emitEnded(position: 100, identity: secondIdentity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.firstEpisode)
        XCTAssertEqual(proxy.clock.position, 37)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.thirdEpisode])
    }

    @MainActor
    func testFinishedEpisodeIsNotQueuedWhenAnotherEpisodePlays() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, keepsInterruptedEpisode: { true })
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        let firstIdentity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: firstIdentity)
        engine.emitEnded(position: 100, identity: firstIdentity)

        proxy.playEpisode(fixture.secondEpisode)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
    }

    @MainActor
    func testEachEpisodeStartsAtTheDefaultSpeedWhilePlayerSpeedLastsForItsSession() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        var defaultRate = 1.5
        let controller = PlaybackController(library: fixture.store, engine: engine, defaultRate: { defaultRate })

        controller.playEpisode(fixture.firstEpisode)
        XCTAssertEqual(controller.projection.playback.rate, 1.5)
        controller.setRate(2)
        controller.pausePlayback()
        controller.playEpisode(fixture.firstEpisode)
        XCTAssertEqual(controller.projection.playback.rate, 2, "the same episode keeps its session speed")

        defaultRate = 1.25
        controller.playEpisode(fixture.secondEpisode)
        XCTAssertEqual(controller.projection.playback.rate, 1.25)
        try await controller.flushPersistence()

        let relaunched = PlaybackController(library: fixture.store, engine: ManualPlaybackEngine(), defaultRate: { 1 })
        XCTAssertEqual(relaunched.projection.playback.rate, 1.25, "a restored session keeps its speed")
    }

    @MainActor
    func testListeningStatisticsCountsPlaybackButNotPauseBufferOrSeek() async throws {
        let fixture = try await makeFixture()
        let statisticsURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: statisticsURL) }
        var uptime: TimeInterval = 1_000
        let statistics = ListeningStatistics(fileURL: statisticsURL, clock: { uptime })
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine, statistics: statistics)
        controller.playEpisode(fixture.firstEpisode)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)

        uptime += 5
        engine.emitTime(5)
        XCTAssertEqual(statistics.secondsListened(to: fixture.firstEpisode.feedID), 5)
        engine.emitBuffering()
        uptime += 8
        engine.emitTime(5)
        engine.emitBuffering(false)
        uptime += 3
        engine.emitTime(8)
        controller.pausePlayback()
        uptime += 12
        engine.emitTime(8)
        XCTAssertEqual(statistics.secondsListened(to: fixture.firstEpisode.feedID), 8)

        controller.seek(to: 75)
        controller.resumePlayback()
        uptime += 4
        engine.emitTime(79)
        controller.saveForBackground()
        XCTAssertEqual(statistics.secondsListened(to: fixture.firstEpisode.feedID), 12)
        let restored = ListeningStatistics(fileURL: statisticsURL)
        XCTAssertEqual(restored.secondsListened(to: fixture.firstEpisode.feedID), 12)

        engine.emitTime(10, identity: PlaybackIdentity(episodeID: fixture.firstEpisode, itemGeneration: 0))
        XCTAssertEqual(statistics.secondsListened(to: fixture.firstEpisode.feedID), 12)
    }

    @MainActor
    private func commitRemoteActions(
        in store: LibraryStore,
        _ actions: [GPodderEpisodeAction],
        cursor: Int,
        pulledAt: Date,
        activeEpisodeID: EpisodeID?
    ) async throws {
        guard let generation = try await store.syncAccount()?.generation else {
            throw TestError.missingSyncAccount
        }
        try await store.commitRemoteEpisodeActions(
            actions,
            cursor: cursor,
            pulledAt: pulledAt,
            isFullPull: false,
            activeEpisodeID: activeEpisodeID,
            expectedGeneration: generation
        )
    }

    @MainActor
    private func makeFixture(
        storeURL: URL? = nil,
        saveHook: (@Sendable () throws -> Void)? = nil,
        chapters: [Chapter] = [],
        firstDuration: TimeInterval? = 100
    ) async throws -> Fixture {
        let store = try await LibraryStore.open(
            storeURL: storeURL,
            inMemory: storeURL == nil,
            saveHook: saveHook
        )
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Test Podcast",
            episodes: [
                Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!,
                        duration: firstDuration, chapters: chapters),
                Episode(guid: "b", title: "B", enclosureURL: URL(string: "https://example.com/b.mp3")!, duration: 100),
                Episode(guid: "c", title: "C", enclosureURL: URL(string: "https://example.com/c.mp3")!, duration: 100)
            ]
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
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
    case missingSyncAccount
    case requestedSaveFailure
}
