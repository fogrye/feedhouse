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
    func testPlayingQueuedEpisodeDropsCompletedCurrentInsteadOfRequeueingIt() async throws {
        let fixture = try await makeFixture()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        proxy.playEpisode(fixture.firstEpisode)
        engine.emitPrepared(duration: 100)
        engine.emitTime(96)
        proxy.addToQueue(fixture.secondEpisode)
        proxy.addToQueue(fixture.thirdEpisode)

        proxy.playQueued(fixture.thirdEpisode)

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.thirdEpisode)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [fixture.secondEpisode])
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 96)
        let identity = try XCTUnwrap(proxy.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitEnded(position: 100, identity: identity)
        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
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
    func testPausedResumeAdoptsRemoteProgressWithoutBoundaryPush() async throws {
        let fixture = try await makeFixture()
        _ = try await fixture.store.configureSyncAccount(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "user",
            deviceID: "phone"
        )
        try await fixture.store.setPlayback(current: fixture.firstEpisode, position: 12)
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
        XCTAssertEqual(fixture.store.snapshot.position, 30)
        XCTAssertEqual(controller.projection.clock.position, 12)
        let markersAfterRemoteCommit = try await fixture.store.syncMarkers()
        XCTAssertFalse(markersAfterRemoteCommit.contains { $0.domain == .playback })

        controller.resumePlayback()
        let remoteResumeCommand = try XCTUnwrap(engine.commands.last)
        guard case let .seek(seekIdentity, position: position, seekGeneration: generation) = remoteResumeCommand else {
            return XCTFail("Expected remote resume seek")
        }
        XCTAssertEqual(seekIdentity, identity)
        XCTAssertEqual(position, 30)
        engine.emitSeekCompletion(position: 30, seekGeneration: generation, identity: identity)

        XCTAssertEqual(controller.projection.playback.state, .playing)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 30)
        XCTAssertEqual(boundaryCount, 1)
        engine.emitTime(31, identity: identity)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.snapshot.position, 31)
    }

    @MainActor
    func testPausedUserSeekSurvivesRemoteProgressOnResume() async throws {
        let fixture = try await makeFixture()
        _ = try await fixture.store.configureSyncAccount(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "user",
            deviceID: "phone"
        )
        try await fixture.store.setPlayback(current: fixture.firstEpisode, position: 12)
        let engine = ManualPlaybackEngine(automaticallyPrepare: false, automaticallyCompleteSeeks: false)
        let controller = PlaybackController(library: fixture.store, engine: engine)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 100, identity: identity)
        engine.emitTransport(isPlaying: false, identity: identity)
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
        XCTAssertEqual(fixture.store.snapshot.position, 100)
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
        let fixture = try await makeFixture()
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
        try await fixture.store.setPlayback(current: fixture.firstEpisode, position: 30)

        proxy.resumePlayback()

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertTrue(proxy.queue.isEmpty)
        XCTAssertEqual(proxy.playback.state, .playing)
        XCTAssertFalse(engine.commands.contains { if case .seek(identity, _, _) = $0 { true } else { false } })
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 100)
    }

    @MainActor
    func testForwardWhenUserPausedAtDisplayedZeroAdvancesAndCompletesCurrent() async throws {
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

        XCTAssertEqual(proxy.playback.identity?.episodeID, fixture.secondEpisode)
        XCTAssertEqual(proxy.playback.state, .playing)
        XCTAssertTrue(proxy.queue.isEmpty)
        try await controller.flushPersistence()
        XCTAssertEqual(fixture.store.episode(id: fixture.firstEpisode)?.progress, 100)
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
        let playbackSave = fixture.store.enqueuePlaybackState(
            current: fixture.firstEpisode,
            position: .infinity,
            queue: [fixture.secondEpisode],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        try await playbackSave.value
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
            expectedGeneration: generation,
            validating: {}
        )
    }

    @MainActor
    private func makeFixture(
        storeURL: URL? = nil,
        saveHook: (@Sendable () throws -> Void)? = nil,
        chapters: [Chapter] = []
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
                        duration: 100, chapters: chapters),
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
