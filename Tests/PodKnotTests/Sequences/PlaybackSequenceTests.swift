import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class PlaybackSequenceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    @MainActor
    func testRemoveReaddBurstRestoresUniqueOrder() async throws {
        var fixture = try await makeFixture()
        fixture.controller.playEpisode(fixture.episodeA)
        try prepare(fixture)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeC)
        fixture.controller.removeQueue(fixture.episodeB)
        fixture.controller.removeQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.addToQueue(fixture.episodeB)
        fixture.controller.playNext(fixture.episodeB)
        fixture.controller.moveQueue(from: 0, to: 1)
        assertState(fixture, current: fixture.episodeA, queue: [fixture.episodeC, fixture.episodeB], position: 0)
        fixture = try await restart(
            fixture, current: fixture.episodeA, queue: [fixture.episodeC, fixture.episodeB], position: 0
        )
        XCTAssertEqual(fixture.controller.projection.playback.state, .paused)
        try await fixture.controller.flushPersistence()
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
        fixture.controller.playEpisode(fixture.episodeA)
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
        fixture.controller.playEpisode(fixture.episodeA)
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
        XCTAssertEqual(previous.store.snapshot.current, current)
        XCTAssertEqual(previous.store.snapshot.queue, queue)
        XCTAssertEqual(previous.store.snapshot.position, position)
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
        XCTAssertEqual(store.snapshot.current, current)
        XCTAssertEqual(store.snapshot.queue, queue)
        XCTAssertEqual(store.snapshot.position, position)
        return restored
    }

    @MainActor
    private func makeFixture() async throws -> Fixture {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let podcast = Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Sequence",
            episodes: ["a", "b", "c"].map { guid in
                Episode(
                    guid: guid, title: guid.uppercased(),
                    enclosureURL: URL(string: "https://example.com/\(guid).mp3")!, duration: 100
                )
            }
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            throw FixtureError.followFailed
        }
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: store, engine: engine)
        return Fixture(
            store: store, engine: engine, controller: controller,
            episodeA: EpisodeID(feedID: feedID, guid: "a"),
            episodeB: EpisodeID(feedID: feedID, guid: "b"),
            episodeC: EpisodeID(feedID: feedID, guid: "c")
        )
    }

    private var storeURL: URL { directory.appendingPathComponent("library.store") }
}

private struct Fixture {
    let store: LibraryStore
    let engine: ManualPlaybackEngine
    let controller: PlaybackController
    let episodeA: EpisodeID
    let episodeB: EpisodeID
    let episodeC: EpisodeID
}

private enum FixtureError: Error { case followFailed }
