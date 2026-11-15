import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Playback sequences that span a relaunch: the reopened store and a new controller must pick up exactly
/// where the previous ones left off.
final class PlaybackRestartScenarioTests: XCTestCase {
    private var storeURL: URL!

    override func setUpWithError() throws {
        storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
    }

    @MainActor
    func testInterruptedProgressSurvivesRestartAndResumes() async throws {
        var fixture = try await makeFixture()
        selectCInterruptingA(&fixture, position: 37)
        fixture = try await restart(
            fixture, current: fixture.episodeC, queue: [fixture.episodeA, fixture.episodeB], position: 0
        )
        XCTAssertEqual(fixture.store.episode(id: fixture.episodeA)?.progress, 37)
        fixture.controller.resumePlayback()
        XCTAssertEqual(fixture.controller.projection.playback.state, .playing)
        fixture.engine.emitEnded(position: 100)
        try prepare(fixture)
        assertState(fixture, current: fixture.episodeA, queue: [fixture.episodeB], position: 37)
        XCTAssertEqual(fixture.controller.projection.playback.state, .playing)
        try await fixture.controller.flushPersistence()
    }

    @MainActor
    func testRemovedInterruptedItemNeverReturnsAfterRestart() async throws {
        var fixture = try await makeFixture()
        selectCInterruptingA(&fixture, position: 37)
        fixture.controller.removeQueue(fixture.episodeA)
        assertState(fixture, current: fixture.episodeC, queue: [fixture.episodeB], position: 0)
        fixture = try await restart(fixture, current: fixture.episodeC, queue: [fixture.episodeB], position: 0)
        fixture.controller.resumePlayback()
        fixture.engine.emitEnded(position: 100)
        try prepare(fixture)
        assertState(fixture, current: fixture.episodeB, queue: [], position: 0)
        XCTAssertFalse(fixture.controller.projection.queue.map(\.episodeID).contains(fixture.episodeA))
        try await fixture.controller.flushPersistence()
    }

    @MainActor
    func testStaleCompletionNeverAdvancesCurrent() async throws {
        let fixture = try await makeFixture()
        fixture.controller.addToQueue(fixture.episodeA)
        fixture.controller.playQueued(fixture.episodeA)
        try prepare(fixture)
        let oldA = try XCTUnwrap(fixture.controller.projection.playback.identity)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeC)
        fixture.controller.playQueued(fixture.episodeC)
        try prepare(fixture)
        let oldC = try XCTUnwrap(fixture.controller.projection.playback.identity)
        fixture.engine.emit(.ended(oldA, position: 100))
        assertState(fixture, current: fixture.episodeC, queue: [fixture.episodeA, fixture.episodeB], position: 0)
        fixture.engine.emitEnded(position: 100, identity: oldC)
        try prepare(fixture)
        assertState(fixture, current: fixture.episodeA, queue: [fixture.episodeB], position: 0)
        fixture.engine.emit(.ended(oldC, position: 100))
        assertState(fixture, current: fixture.episodeA, queue: [fixture.episodeB], position: 0)
        try await fixture.controller.flushPersistence()
    }

    @MainActor
    func testClearPreservesCurrentAndRejectsRemovedSelection() async throws {
        var fixture = try await makeFixture()
        fixture.controller.playEpisode(fixture.episodeA)
        try prepare(fixture)
        fixture.engine.emitTime(37)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeC)
        fixture.controller.clearQueue()
        fixture.controller.clearQueue()
        fixture.controller.saveForBackground()
        assertState(fixture, current: fixture.episodeA, queue: [], position: 37)
        fixture = try await restart(fixture, current: fixture.episodeA, queue: [], position: 37)
        fixture.controller.playQueued(fixture.episodeB)
        assertState(fixture, current: fixture.episodeA, queue: [], position: 37)
        XCTAssertNotNil(fixture.controller.projection.actionError)
        try await fixture.controller.flushPersistence()
    }

    @MainActor
    func testCompletionBoundaryDuringSwitchDoesNotRequeueA() async throws {
        var fixture = try await makeFixture()
        fixture.controller.playEpisode(fixture.episodeA)
        try prepare(fixture)
        fixture.engine.emitTime(96)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeC)
        fixture.controller.playQueued(fixture.episodeC)
        try prepare(fixture)
        assertState(fixture, current: fixture.episodeC, queue: [fixture.episodeB], position: 0)
        fixture = try await restart(fixture, current: fixture.episodeC, queue: [fixture.episodeB], position: 0)
        XCTAssertEqual(fixture.store.episode(id: fixture.episodeA)?.progress, 96)
        fixture.controller.resumePlayback()
        fixture.engine.emitEnded(position: 100)
        try prepare(fixture)
        assertState(fixture, current: fixture.episodeB, queue: [], position: 0)
        try await fixture.controller.flushPersistence()
    }

    @MainActor
    private func selectCInterruptingA(_ fixture: inout Fixture, position: Double) {
        fixture.controller.addToQueue(fixture.episodeA)
        fixture.controller.playQueued(fixture.episodeA)
        fixture.engine.emitPrepared(duration: 100)
        fixture.engine.emitTime(position)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeC)
        fixture.controller.playQueued(fixture.episodeC)
        fixture.engine.emitPrepared(duration: 100)
        assertState(fixture, current: fixture.episodeC, queue: [fixture.episodeA, fixture.episodeB], position: 0)
    }

    @MainActor
    private func prepare(_ fixture: Fixture) throws {
        let identity = try XCTUnwrap(fixture.controller.projection.playback.identity)
        fixture.engine.emitPrepared(duration: 100, identity: identity)
    }

    @MainActor
    private func assertState(_ fixture: Fixture, current: EpisodeID?, queue: [EpisodeID], position: Double) {
        XCTAssertEqual(fixture.controller.projection.playback.identity?.episodeID, current)
        XCTAssertEqual(fixture.controller.projection.queue.map(\.episodeID), queue)
        XCTAssertEqual(fixture.controller.projection.clock.position, position)
    }

    @MainActor
    private func restart(
        _ previous: Fixture, current: EpisodeID?, queue: [EpisodeID], position: Double
    ) async throws -> Fixture {
        try await previous.controller.flushPersistence()
        previous.engine.eventHandler = nil
        let store = try await LibraryStore.open(storeURL: storeURL)
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: store, engine: engine)
        let restored = Fixture(
            store: store, engine: engine, controller: controller,
            episodeA: previous.episodeA, episodeB: previous.episodeB, episodeC: previous.episodeC
        )
        try prepare(restored)
        assertState(restored, current: current, queue: queue, position: position)
        XCTAssertEqual(restored.controller.projection.playback.state, .paused)
        XCTAssertEqual(store.session.current, current)
        XCTAssertEqual(store.session.queue, queue)
        XCTAssertEqual(store.session.position, position)
        return restored
    }

    @MainActor
    private func makeFixture() async throws -> Fixture {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let episodes = try await store.followTestPodcast()
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: store, engine: engine)
        return Fixture(
            store: store, engine: engine, controller: controller,
            episodeA: episodes.a, episodeB: episodes.b, episodeC: episodes.c
        )
    }
}

private struct Fixture {
    let store: LibraryStore
    let engine: ManualPlaybackEngine
    let controller: PlaybackController
    let episodeA: EpisodeID
    let episodeB: EpisodeID
    let episodeC: EpisodeID
}
