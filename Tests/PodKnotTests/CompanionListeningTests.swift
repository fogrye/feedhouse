import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class CompanionListeningTests: XCTestCase {
    private let firstPass = UUID(uuidString: "00000000-0000-0000-0000-000000000011")!
    private let secondPass = UUID(uuidString: "00000000-0000-0000-0000-000000000022")!

    private func state(_ pass: UUID, started: Date, updated: Date,
                       position: TimeInterval, furthest: TimeInterval,
                       played: Bool = false) -> ListeningState {
        ListeningState(passID: pass, passStartedAt: started, position: position,
                       furthestPosition: furthest, isPlayed: played,
                       completedAt: played ? updated : nil, updatedAt: updated)
    }

    func testBackwardSeekBeatsPriorProgressAndStaleAndDuplicateCannotRewindIt() {
        let start = Date(timeIntervalSince1970: 1_000)
        let old = state(firstPass, started: start, updated: start.addingTimeInterval(10),
                        position: 200, furthest: 200)
        let sought = state(firstPass, started: start, updated: start.addingTimeInterval(20),
                           position: 35, furthest: 200)
        let merged = CompanionListeningRules.merge(local: old, incoming: sought)
        XCTAssertEqual(merged?.position, 35)
        XCTAssertEqual(merged?.furthestPosition, 200)
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: sought))
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: old))
    }

    func testIndependentlyImportedInitialPassesExchangeProgressWithoutCallingCheckpointAReset() {
        let initial = ListeningState(passID: firstPass)
        let time = Date(timeIntervalSince1970: 1_000)
        let watchCheckpoint = ListeningState(
            passID: secondPass, position: 80, furthestPosition: 80, updatedAt: time
        )
        let merged = CompanionListeningRules.merge(local: initial, incoming: watchCheckpoint)
        XCTAssertEqual(merged?.passID, firstPass)
        XCTAssertEqual(merged?.position, 80)
        let phoneSeek = ListeningState(
            passID: firstPass, position: 12, furthestPosition: 80,
            updatedAt: time.addingTimeInterval(10), lastLocalSeekAt: time.addingTimeInterval(10)
        )
        let onWatch = CompanionListeningRules.merge(local: watchCheckpoint, incoming: phoneSeek)
        XCTAssertEqual(onWatch?.passID, secondPass)
        XCTAssertEqual(onWatch?.position, 12)
        XCTAssertEqual(onWatch?.furthestPosition, 80)
        let reset = ListeningState(
            passID: firstPass, passStartedAt: time.addingTimeInterval(20),
            updatedAt: time.addingTimeInterval(20)
        )
        let restarted = CompanionListeningRules.merge(local: onWatch!, incoming: reset)
        XCTAssertEqual(restarted?.passID, firstPass)
        XCTAssertEqual(restarted?.furthestPosition, 0)
        XCTAssertNil(CompanionListeningRules.merge(
            local: restarted!,
            incoming: ListeningState(
                passID: secondPass, position: 100, furthestPosition: 100,
                updatedAt: time.addingTimeInterval(30)
            )
        ))
    }

    func testRestartClearsPlayedAndRejectsOlderPassEvenWithLaterCheckpointTimestamp() {
        let start = Date(timeIntervalSince1970: 1_000)
        let completed = state(firstPass, started: start, updated: start.addingTimeInterval(20),
                              position: 200, furthest: 200, played: true)
        let reset = state(secondPass, started: start.addingTimeInterval(30),
                          updated: start.addingTimeInterval(30), position: 0, furthest: 0)
        let merged = CompanionListeningRules.merge(local: completed, incoming: reset)
        XCTAssertEqual(merged?.position, 0)
        XCTAssertEqual(merged?.furthestPosition, 0)
        XCTAssertEqual(merged?.isPlayed, false)
        let delayed = state(firstPass, started: start, updated: start.addingTimeInterval(40),
                            position: 190, furthest: 200, played: true)
        XCTAssertNil(CompanionListeningRules.merge(local: merged!, incoming: delayed))
    }

    @MainActor
    func testDurableMergeDefersActivePlaybackAndSurvivesReopenWithoutAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("library.store")
        let library = try await LibraryStore.open(storeURL: storeURL)
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/companion.xml")!,
            effectiveURL: URL(string: "https://example.com/companion.xml")!,
            title: "Companion", episodes: [Episode(
                guid: "episode", title: "Listening", enclosureURL: URL(string: "https://example.com/audio.mp3")!
            )]
        )
        let outcome = try await library.follow(podcast)
        let feedID: FeedID
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): feedID = id
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        let start = Date(timeIntervalSinceNow: -100)
        let first = CompanionListeningUpdate(episodeID: episodeID, state: state(
            firstPass, started: start, updated: start.addingTimeInterval(10), position: 180, furthest: 180
        ))
        let deferred = try await library.applyCompanionListening(first) { episodeID }
        XCTAssertFalse(deferred)
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 0)
        let imported = try await library.applyCompanionListening(first) { nil }
        XCTAssertTrue(imported)
        let seek = CompanionListeningUpdate(episodeID: episodeID, state: state(
            firstPass, started: start, updated: start.addingTimeInterval(20), position: 25, furthest: 180
        ))
        let sought = try await library.applyCompanionListening(seek) { nil }
        let duplicate = try await library.applyCompanionListening(first) { nil }
        XCTAssertTrue(sought)
        XCTAssertTrue(duplicate)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: episodeID)?.progress, 25)
        XCTAssertEqual(reopened.episode(id: episodeID)?.listening.furthestPosition, 180)
        let account = try await reopened.syncAccount()
        XCTAssertNil(account)
    }
    @MainActor
    func testPhoneCommandAcknowledgesActualSelectionAndRejectsMissingEpisode() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/remote.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Remote Podcast",
            episodes: [
                Episode(guid: "selected", title: "Selected Episode",
                        enclosureURL: URL(string: "https://example.com/selected.mp3")!, duration: 120),
                Episode(guid: "other", title: "Other Episode",
                        enclosureURL: URL(string: "https://example.com/other.mp3")!, duration: 120)
            ])
        let outcome = try await library.follow(podcast)
        let feedID: FeedID
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): feedID = id
        }
        let selected = EpisodeID(feedID: feedID, guid: "selected")
        let other = EpisodeID(feedID: feedID, guid: "other")
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)

        let missing = await phone.execute(.select(EpisodeID(feedID: feedID, guid: "absent")))
        XCTAssertNotNil(missing.error)
        XCTAssertNil(missing.snapshot?.episodeID)
        let accepted = await phone.execute(.select(selected))
        XCTAssertNil(accepted.error)
        XCTAssertEqual(accepted.snapshot?.episodeID, selected)
        XCTAssertEqual(accepted.snapshot?.title, "Selected Episode")
        engine.emitTransport(isPlaying: true)
        let preserved = await phone.execute(.takeOverIfIdle(other, 42))
        XCTAssertNil(preserved.error)
        XCTAssertEqual(preserved.snapshot?.episodeID, selected)
        XCTAssertTrue(try XCTUnwrap(preserved.snapshot).isPlaying)
        let paused = await phone.execute(.pause)
        XCTAssertNil(paused.error)
        XCTAssertEqual(paused.snapshot?.episodeID, selected)
        XCTAssertFalse(try XCTUnwrap(paused.snapshot).isPlaying)
        let takenOver = await phone.execute(.takeOverIfIdle(other, 42))
        XCTAssertNil(takenOver.error)
        XCTAssertEqual(takenOver.snapshot?.episodeID, other)
        XCTAssertEqual(takenOver.snapshot?.position, 42)
    }

    func testSnapshotFromBuildWithoutRateStillDecodes() throws {
        let legacy = Data(#"{"position":12,"isPlaying":false,"queue":[]}"#.utf8)
        let snapshot = try JSONDecoder().decode(CompanionRemoteSnapshot.self, from: legacy)
        XCTAssertNil(snapshot.rate)
        XCTAssertEqual(snapshot.position, 12)
    }

    @MainActor
    func testPhoneRateCommandAppliesSupportedSpeedsOnly() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/rate.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Rate",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 120)]
        ))
        let feedID: FeedID
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): feedID = id
        }
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)
        _ = await phone.execute(.select(EpisodeID(feedID: feedID, guid: "episode")))

        let rejected = await phone.execute(.setRate(3))
        XCTAssertNotNil(rejected.error)
        XCTAssertEqual(rejected.snapshot?.rate, 1)
        let accepted = await phone.execute(.setRate(1.5))
        XCTAssertNil(accepted.error)
        XCTAssertEqual(accepted.snapshot?.rate, 1.5)
    }

    @MainActor
    func testPausedPhoneAdoptsCompanionBackwardSeekBeforeResuming() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/paused-companion.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Companion",
            episodes: [Episode(guid: "episode", title: "Episode",
                               enclosureURL: URL(string: "https://example.com/episode.mp3")!, duration: 120)]
        ))
        let feedID: FeedID
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): feedID = id
        }
        let id = EpisodeID(feedID: feedID, guid: "episode")
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        controller.playEpisode(id)
        try await controller.flushPersistence()
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitTime(75, identity: identity)
        controller.pausePlayback()
        try await controller.flushPersistence()
        let old = try XCTUnwrap(library.episode(id: id)).listening
        let incoming = ListeningState(
            passID: old.passID, passStartedAt: old.passStartedAt,
            position: 20, furthestPosition: 75,
            updatedAt: (old.updatedAt ?? Date()).addingTimeInterval(1)
        )
        let applied = try await library.applyCompanionListening(
            CompanionListeningUpdate(episodeID: id, state: incoming)
        ) { controller.activeEpisodeID }
        XCTAssertTrue(applied)
        XCTAssertEqual(controller.projection.clock.position, 20)
        XCTAssertEqual(controller.projection.playback.state, .paused)
        controller.resumePlayback()
        XCTAssertEqual(controller.projection.clock.position, 20)
        engine.emitTime(21, identity: identity)
        controller.pausePlayback()
        try await controller.flushPersistence()
        XCTAssertEqual(library.episode(id: id)?.progress, 21)
        XCTAssertEqual(library.episode(id: id)?.listening.furthestPosition, 75)
    }


}
