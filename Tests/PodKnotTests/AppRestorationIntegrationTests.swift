import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class AppRestorationIntegrationTests: XCTestCase {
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
    func testOfflineQueuePlaybackRestoresPausedWithoutAutoplay() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Offline",
            episodes: [
                Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 60),
                Episode(guid: "two", title: "Two", enclosureURL: URL(string: "https://example.com/two.mp3")!, duration: 60),
            ]
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected follow")
        }
        let current = EpisodeID(feedID: feedID, guid: "one")
        let queued = EpisodeID(feedID: feedID, guid: "two")
        let localURL = downloadsDirectory.appendingPathComponent("files/offline.mp3")
        try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("offline audio".utf8).write(to: localURL)
        try await store.recordDownload(episodeID: current, relativePath: "files/offline.mp3", byteCount: 13)
        let selected = try await store.selectPlaybackEpisode(current)
        let selection = try XCTUnwrap(selected)
        let metadata = PlaybackSessionMetadata(
            queue: [queued],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        try await store.enqueuePlaybackCheckpoint(
            PlaybackCheckpoint(
                token: selection.token,
                position: 37.75,
                mediaDuration: 60,
                occurredAt: Date(),
                reason: .pause
            ),
            metadata: metadata
        ).value

        let reloadedStore = try await LibraryStore.open(storeURL: storeURL)
        let downloads = try DownloadService(
            library: reloadedStore,
            directory: downloadsDirectory,
            sessionConfiguration: .ephemeral,
            freeBytes: { 1_000_000 }
        )
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: reloadedStore, downloads: downloads, engine: engine)
        engine.emitTransport(isPlaying: false)

        XCTAssertEqual(downloads.localURL(for: current), localURL)
        XCTAssertEqual(controller.projection.playback.identity?.episodeID, current)
        XCTAssertEqual(controller.projection.playback.state, .paused)
        XCTAssertEqual(controller.projection.clock.position, 37.75)
        XCTAssertEqual(controller.projection.playback.duration, 60)
        XCTAssertEqual(controller.projection.queue.map(\.episodeID), [queued])
        XCTAssertTrue(engine.commands.contains { command in
            if case let .replace(_, position, rate, shouldPlay) = command {
                return position == 37.75 && rate == 1.25 && !shouldPlay
            }
            return false
        })
        XCTAssertFalse(engine.commands.contains { command in
            if case .play = command { return true }
            return false
        })
    }

    private var storeURL: URL {
        directory.appendingPathComponent("library.store")
    }

    private var downloadsDirectory: URL {
        directory.appendingPathComponent("downloads", isDirectory: true)
    }
}
