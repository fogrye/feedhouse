import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class LibraryStoreIntegrationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    @MainActor
    func testExplicitSaveAndReloadRestoresFollowQueueCurrentPositionAndDownloadMetadata() throws {
        let store = try LibraryStore(storeURL: storeURL)
        let outcome = try store.follow(podcast)
        guard case let .followed(feedID) = outcome else { return XCTFail("Expected a new follow") }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")

        try store.setPlayback(current: first, position: 42)
        try store.setQueue([second])
        try store.recordDownload(episodeID: first, relativePath: "downloads/one.mp3", byteCount: 123)
        let expected = store.snapshot

        let reloaded = try LibraryStore(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot, expected)
    }

    @MainActor
    func testCreatesParentDirectoryForNestedPersistentStore() throws {
        let nestedStoreURL = directory
            .appendingPathComponent("nested")
            .appendingPathComponent("stores")
            .appendingPathComponent("library.store")
        let parentDirectory = nestedStoreURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false

        XCTAssertFalse(FileManager.default.fileExists(atPath: parentDirectory.path))
        _ = try LibraryStore(storeURL: nestedStoreURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    @MainActor
    func testRedirectAliasesDeduplicateWithoutChangingStableFeedID() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else { return XCTFail("Expected a new follow") }
        let alias = Podcast(
            requestedURL: URL(string: "https://example.com/redirect.xml")!,
            effectiveURL: URL(string: "https://example.com/redirect.xml")!,
            title: "Example",
            episodes: []
        )

        XCTAssertEqual(try store.follow(alias), .alreadyFollowing(feedID))
        let reloaded = try LibraryStore(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.podcasts.map(\.feedID), [feedID])
    }

    @MainActor
    func testDuplicateFollowDoesNotDuplicateRows() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else { return XCTFail("Expected a new follow") }

        XCTAssertEqual(try store.follow(podcast), .alreadyFollowing(feedID))
        XCTAssertEqual(store.snapshot.podcasts.map(\.feedID), [feedID])
    }

    @MainActor
    func testRefreshUpdatesExistingEpisodeChaptersWithoutLosingPlaybackState() async throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try store.setPlayback(current: episodeID, position: 42)
        let refreshed = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.effectiveURL,
            title: podcast.title,
            episodes: [
                Episode(
                    guid: "one",
                    title: "One",
                    enclosureURL: URL(string: "https://example.com/one.mp3")!,
                    duration: 60,
                    chapters: [Chapter(title: "Opening", startTime: 0)]
                )
            ]
        )

        await store.refreshFollowedPodcasts { url in
            XCTAssertEqual(url, self.podcast.requestedURL)
            return refreshed
        }

        XCTAssertEqual(store.episode(id: episodeID)?.chapters, refreshed.episodes[0].chapters)
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 42)
        XCTAssertEqual(store.snapshot.current, episodeID)
        XCTAssertEqual(store.snapshot.position, 42)
    }

    @MainActor
    func testUnfollowPersistsAndRefollowReusesFeedIDAndRetainedState() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else { return XCTFail("Expected a new follow") }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        let localFile = directory.appendingPathComponent("downloads/one.mp3")
        try FileManager.default.createDirectory(
            at: localFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("audio".utf8).write(to: localFile)

        try store.setPlayback(current: first, position: 42)
        try store.setQueue([second])
        try store.recordDownload(episodeID: first, relativePath: "downloads/one.mp3", byteCount: 5)
        try store.unfollow(feedID: feedID)

        let unfollowed = try LibraryStore(storeURL: storeURL)
        XCTAssertTrue(unfollowed.snapshot.podcasts.isEmpty)
        assertRetainedState(unfollowed, first: first, second: second, localFile: localFile)

        let requestedAlias = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.requestedURL,
            title: podcast.title,
            episodes: []
        )
        XCTAssertEqual(try unfollowed.follow(requestedAlias), .followed(feedID))
        try unfollowed.unfollow(feedID: feedID)

        let effectiveAlias = Podcast(
            requestedURL: podcast.effectiveURL,
            effectiveURL: podcast.effectiveURL,
            title: podcast.title,
            episodes: []
        )
        XCTAssertEqual(try unfollowed.follow(effectiveAlias), .followed(feedID))

        let reloaded = try LibraryStore(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.podcasts.map(\.feedID), [feedID])
        assertRetainedState(reloaded, first: first, second: second, localFile: localFile)
    }

    @MainActor
    private func assertRetainedState(
        _ store: LibraryStore,
        first: EpisodeID,
        second: EpisodeID,
        localFile: URL
    ) {
        XCTAssertEqual(store.snapshot.episodes.map(\.id), [first, second])
        XCTAssertEqual(store.snapshot.current, first)
        XCTAssertEqual(store.snapshot.position, 42)
        XCTAssertEqual(store.snapshot.queue, [second])
        XCTAssertEqual(store.episode(id: first)?.progress, 42)
        XCTAssertEqual(
            store.snapshot.downloads[first],
            DownloadMetadata(relativePath: "downloads/one.mp3", byteCount: 5)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: localFile.path))
    }

    private var storeURL: URL {
        directory.appendingPathComponent("library.store")
    }

    private var podcast: Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/redirect.xml")!,
            title: "Example",
            episodes: [
                Episode(
                    guid: "one",
                    title: "One",
                    enclosureURL: URL(string: "https://example.com/one.mp3")!,
                    duration: 60
                ),
                Episode(
                    guid: "two",
                    title: "Two",
                    enclosureURL: URL(string: "https://example.com/two.mp3")!,
                    duration: 60
                )
            ]
        )
    }
}
