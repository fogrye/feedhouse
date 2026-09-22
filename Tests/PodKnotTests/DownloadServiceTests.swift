import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore
// swiftlint:disable large_tuple line_length trailing_comma

final class DownloadServiceTests: XCTestCase {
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
    func testDelegateProgressFinishMovesFileThenPersistsRelativeLocalPath() throws {
        let fixture = try makeFixture()
        let service = try makeService(library: fixture.store)
        let staged = downloadsDirectory.appendingPathComponent("staging/finished.part")
        let audio = Data("offline audio".utf8)
        try audio.write(to: staged)

        service.receiveProgress(episodeID: fixture.episode.id, bytesWritten: 4, bytesExpected: 12)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloading(progress: 1.0 / 3.0))

        service.receiveFinished(episodeID: fixture.episode.id, stagedURL: staged, bytesExpected: 12)

        let metadata = try XCTUnwrap(fixture.store.snapshot.downloads[fixture.episode.id])
        let localURL = try XCTUnwrap(service.localURL(for: fixture.episode.id))
        XCTAssertTrue(metadata.relativePath.hasPrefix("files/"))
        XCTAssertEqual(try Data(contentsOf: localURL), audio)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloaded(relativePath: metadata.relativePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))

        let reloaded = try LibraryStore(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.downloads[fixture.episode.id], metadata)
    }

    @MainActor
    func testFinishCallbackStagesFileBeforeReturning() throws {
        let fixture = try makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("callback-temporary.mp3")
        let audio = Data("callback audio".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)

        service.delegate.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporaryURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
        let staged = try FileManager.default.contentsOfDirectory(
            at: downloadsDirectory.appendingPathComponent("staging"),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(try Data(contentsOf: staged[0]), audio)
    }

    @MainActor
    func testBackgroundEventsCallbackBeforeHandlerWaitsForFinishedDownloadPersistence() async throws {
        let fixture = try makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("callback-before-handler.mp3")
        let audio = Data("callback before handler".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        let completion = expectation(description: "background completion")
        var completionCount = 0

        service.delegate.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporaryURL)
        service.delegate.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        service.completeBackgroundEvents {
            completionCount += 1
            completion.fulfill()
        }

        XCTAssertEqual(completionCount, 0)
        await fulfillment(of: [completion], timeout: 1)
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(service.localURL(for: fixture.episode.id))), audio)
    }

    @MainActor
    func testBackgroundEventsHandlerBeforeCallbackWaitsForFinishedDownloadPersistence() async throws {
        let fixture = try makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("handler-before-callback.mp3")
        let audio = Data("handler before callback".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        let completion = expectation(description: "background completion")
        var completionCount = 0

        service.completeBackgroundEvents {
            completionCount += 1
            completion.fulfill()
        }
        service.delegate.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporaryURL)
        service.delegate.urlSessionDidFinishEvents(forBackgroundURLSession: session)

        XCTAssertEqual(completionCount, 0)
        await fulfillment(of: [completion], timeout: 1)
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(service.localURL(for: fixture.episode.id))), audio)
    }

    @MainActor
    func testSaveFailurePreservesPriorMappingAndStagesNewFileForCleanup() throws {
        var failSave = false
        let fixture = try makeFixture(saveHook: {
            if failSave { throw FixtureError.saveFailed }
        })
        let oldURL = downloadsDirectory.appendingPathComponent("files/old.mp3")
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldURL)
        try fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/old.mp3", byteCount: 3)
        let service = try makeService(library: fixture.store)
        let staged = downloadsDirectory.appendingPathComponent("staging/new.part")
        try Data("new".utf8).write(to: staged)
        failSave = true

        service.receiveFinished(episodeID: fixture.episode.id, stagedURL: staged, bytesExpected: 3)

        XCTAssertEqual(fixture.store.snapshot.downloads[fixture.episode.id], DownloadMetadata(relativePath: "files/old.mp3", byteCount: 3))
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(service.localURL(for: fixture.episode.id))), Data("old".utf8))
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .failed(.persistence))
        XCTAssertTrue(service.unreferencedFiles.contains { $0.lastPathComponent != "old.mp3" })
    }

    @MainActor
    func testRemoveDownloadRestoresFileWhenRecordRemovalSaveFails() throws {
        var failSave = false
        let fixture = try makeFixture(saveHook: {
            if failSave { throw FixtureError.saveFailed }
        })
        let oldURL = downloadsDirectory.appendingPathComponent("files/remove.mp3")
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("remove".utf8).write(to: oldURL)
        try fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/remove.mp3", byteCount: 6)
        let service = try makeService(library: fixture.store)
        failSave = true

        service.remove(fixture.episode.id)

        XCTAssertEqual(fixture.store.snapshot.downloads[fixture.episode.id], DownloadMetadata(relativePath: "files/remove.mp3", byteCount: 6))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try Data(contentsOf: oldURL), Data("remove".utf8))

        failSave = false
        service.remove(fixture.episode.id)
        XCTAssertNil(fixture.store.snapshot.downloads[fixture.episode.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
    }

    @MainActor
    func testRestoreDropsMissingFileAndKeepsValidCompletedFile() throws {
        let fixture = try makeFixture(secondEpisode: true)
        let validURL = downloadsDirectory.appendingPathComponent("files/valid.mp3")
        try FileManager.default.createDirectory(at: validURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("valid".utf8).write(to: validURL)
        try fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/valid.mp3", byteCount: 5)
        let missingID = try XCTUnwrap(fixture.secondEpisode?.id)
        try fixture.store.recordDownload(episodeID: missingID, relativePath: "files/missing.mp3", byteCount: 7)

        let service = try makeService(library: fixture.store)
        service.restore(tasks: [])

        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloaded(relativePath: "files/valid.mp3"))
        XCTAssertEqual(service.items[missingID]?.state, .failed(.missingFile))
        XCTAssertNotNil(service.localURL(for: fixture.episode.id))
        XCTAssertNil(service.localURL(for: missingID))
    }

    @MainActor
    func testRestoreScansDownloadsOffMainActor() async throws {
        let fixture = try makeFixture()
        let scan = expectation(description: "download scan")
        let probe = ThreadProbe()
        let service = try DownloadService(
            library: fixture.store,
            directory: downloadsDirectory,
            sessionConfiguration: .ephemeral,
            freeBytes: {
                probe.record(isMainThread: Thread.isMainThread)
                scan.fulfill()
                return 1_000_000
            }
        )
        XCTAssertEqual(probe.callCount, 0)

        service.restore()

        await fulfillment(of: [scan], timeout: 2)
        XCTAssertEqual(probe.callCount, 1)
        XCTAssertFalse(probe.wasCalledOnMainThread)
    }

    @MainActor
    func testTransportCancelAndStorageFullUseDistinctStates() throws {
        let fixture = try makeFixture()
        let service = try makeService(library: fixture.store)

        service.receiveCompletion(episodeID: fixture.episode.id, errorDescription: "offline", cancelled: false)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .failed(.transport(message: "offline")))
        service.cancel(fixture.episode.id)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .cancelled)

        let noSpace = try DownloadService(
            library: fixture.store,
            directory: directory.appendingPathComponent("no-space"),
            sessionConfiguration: .ephemeral,
            freeBytes: { 0 }
        )
        noSpace.start(fixture.episode)
        XCTAssertEqual(noSpace.items[fixture.episode.id]?.state, .failed(.storageFull))
    }

    @MainActor
    func testRestoredBackgroundTaskDescriptionMapsOnlyItsScopedEpisode() throws {
        let fixture = try makeFixture()
        let session = URLSession(configuration: .ephemeral)
        let valid = session.downloadTask(with: fixture.episode.enclosureURL)
        valid.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        let unknownID = EpisodeID(feedID: FeedID(rawValue: "other-feed"), guid: "other-guid")
        let invalid = session.downloadTask(with: fixture.episode.enclosureURL)
        invalid.taskDescription = DownloadService.taskDescription(for: unknownID)
        let malformed = session.downloadTask(with: fixture.episode.enclosureURL)
        malformed.taskDescription = "not-a-podknot-download"
        let service = try makeService(library: fixture.store)

        service.restore(tasks: [valid, invalid, malformed])

        XCTAssertEqual(service.items[fixture.episode.id]?.state, .queued)
        XCTAssertEqual(service.items[unknownID]?.state, .failed(.invalidTaskIdentity))
        XCTAssertEqual(service.invalidTaskCount, 1)
    }

    @MainActor
    private func makeFixture(
        secondEpisode: Bool = false,
        saveHook: (() throws -> Void)? = nil
    ) throws -> (store: LibraryStore, episode: StoredEpisode, secondEpisode: StoredEpisode?) {
        let store = try LibraryStore(storeURL: storeURL, saveHook: saveHook)
        let episodes = [
            Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 60),
        ] + (secondEpisode ? [
            Episode(guid: "two", title: "Two", enclosureURL: URL(string: "https://example.com/two.mp3")!, duration: 60),
        ] : [])
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Downloads",
            episodes: episodes
        )
        guard case let .followed(feedID) = try store.follow(podcast),
              let episode = store.episode(id: EpisodeID(feedID: feedID, guid: "one"))
        else {
            throw FixtureError.followFailed
        }
        return (store, episode, store.episode(id: EpisodeID(feedID: feedID, guid: "two")))
    }

    @MainActor
    private func makeService(library: LibraryStore) throws -> DownloadService {
        try DownloadService(
            library: library,
            directory: downloadsDirectory,
            sessionConfiguration: .ephemeral,
            freeBytes: { 1_000_000 }
        )
    }

    private var storeURL: URL {
        directory.appendingPathComponent("library.store")
    }

    private var downloadsDirectory: URL {
        directory.appendingPathComponent("downloads", isDirectory: true)
    }
}

private final class ThreadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var calledOnMainThread = false

    var callCount: Int {
        lock.withLock { calls }
    }

    var wasCalledOnMainThread: Bool {
        lock.withLock { calledOnMainThread }
    }

    func record(isMainThread: Bool) {
        lock.withLock {
            calls += 1
            calledOnMainThread = calledOnMainThread || isMainThread
        }
    }
}

private enum FixtureError: Error {
    case followFailed
    case saveFailed
}
// swiftlint:enable large_tuple line_length trailing_comma
