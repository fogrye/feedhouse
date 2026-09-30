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
    func testDelegateProgressFinishMovesFileThenPersistsRelativeLocalPath() async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let task = makeRestoredTask(for: fixture.episode, service: service)
        let staged = downloadsDirectory.appendingPathComponent("staging/finished.part")
        let audio = Data("offline audio".utf8)
        try audio.write(to: staged)

        service.receiveProgress(episodeID: fixture.episode.id, task: task, bytesWritten: 4, bytesExpected: 12)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloading(progress: 1.0 / 3.0))

        await service.receiveFinished(episodeID: fixture.episode.id, task: task, stagedURL: staged, bytesExpected: 12)

        let metadata = try XCTUnwrap(fixture.store.snapshot.downloads[fixture.episode.id])
        let localURL = try XCTUnwrap(service.localURL(for: fixture.episode.id))
        XCTAssertTrue(metadata.relativePath.hasPrefix("files/"))
        XCTAssertEqual(try Data(contentsOf: localURL), audio)
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloaded(relativePath: metadata.relativePath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))

        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.downloads[fixture.episode.id], metadata)
    }

    @MainActor
    func testDownloadsAreExcludedFromBackupIncludingExistingFiles() async throws {
        let existing = downloadsDirectory.appendingPathComponent("files/existing.mp3")
        try FileManager.default.createDirectory(
            at: existing.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("saved before the flag".utf8).write(to: existing)
        let filesystem = try DownloadFilesystem(rootDirectory: downloadsDirectory, freeBytesProvider: { 1_000 })
        XCTAssertTrue(filesystem.isExcludedFromBackup(downloadsDirectory))
        XCTAssertTrue(filesystem.isExcludedFromBackup(filesystem.filesDirectory))

        let metadata = DownloadMetadata(relativePath: "files/existing.mp3", byteCount: 21)
        let episodeID = EpisodeID(feedID: FeedID(rawValue: "https://example.com/feed.xml"), guid: "existing")
        _ = filesystem.reconcile(downloads: [episodeID: metadata])
        XCTAssertTrue(filesystem.isExcludedFromBackup(existing))

        let staged = filesystem.stagingDirectory.appendingPathComponent("new.part")
        try Data("new download".utf8).write(to: staged)
        let committed = try filesystem.commit(staged, fileExtension: "mp3")
        XCTAssertTrue(filesystem.isExcludedFromBackup(committed.url))
    }

    @MainActor
    func testFinishCallbackStagesFileBeforeReturning() async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("callback-temporary.mp3")
        let audio = Data("callback audio".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        service.restore(tasks: [task])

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
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("callback-before-handler.mp3")
        let audio = Data("callback before handler".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        service.restore(tasks: [task])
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
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let session = URLSession(configuration: .ephemeral)
        let temporaryURL = directory.appendingPathComponent("handler-before-callback.mp3")
        let audio = Data("handler before callback".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        service.restore(tasks: [task])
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
    func testFailedReplacementRetainsPriorDownloadAndRemovesNewFile() async throws {
        let saveControl = SaveHookControl()
        let fixture = try await makeFixture(saveHook: {
            if saveControl.shouldFail { throw FixtureError.saveFailed }
        })
        let oldURL = downloadsDirectory.appendingPathComponent("files/old.mp3")
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldURL)
        try await fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/old.mp3", byteCount: 3)
        let service = try makeService(library: fixture.store)
        let task = makeRestoredTask(for: fixture.episode, service: service)
        let staged = downloadsDirectory.appendingPathComponent("staging/new.part")
        try Data("new".utf8).write(to: staged)
        saveControl.setFailing(true)

        await service.receiveFinished(episodeID: fixture.episode.id, task: task, stagedURL: staged, bytesExpected: 3)

        let reloadedStore = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(
            reloadedStore.snapshot.downloads[fixture.episode.id],
            DownloadMetadata(relativePath: "files/old.mp3", byteCount: 3)
        )
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloaded(relativePath: "files/old.mp3"))
        XCTAssertEqual(try Data(contentsOf: oldURL), Data("old".utf8))
        let filesDirectory = downloadsDirectory.appendingPathComponent("files", isDirectory: true)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: filesDirectory.path), ["old.mp3"])
        XCTAssertTrue(saveControl.failureCount > 0)
    }

    @MainActor
    func testRemoveDownloadRestoresFileWhenRecordRemovalSaveFails() async throws {
        let saveControl = SaveHookControl()
        let fixture = try await makeFixture(saveHook: {
            if saveControl.shouldFail { throw FixtureError.saveFailed }
        })
        let oldURL = downloadsDirectory.appendingPathComponent("files/remove.mp3")
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("remove".utf8).write(to: oldURL)
        try await fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/remove.mp3", byteCount: 6)
        let service = try makeService(library: fixture.store)
        saveControl.setFailing(true)

        await service.remove(fixture.episode.id)

        XCTAssertEqual(fixture.store.snapshot.downloads[fixture.episode.id], DownloadMetadata(relativePath: "files/remove.mp3", byteCount: 6))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try Data(contentsOf: oldURL), Data("remove".utf8))

        saveControl.setFailing(false)
        await service.remove(fixture.episode.id)
        XCTAssertNil(fixture.store.snapshot.downloads[fixture.episode.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
    }

    @MainActor
    func testRestoreDropsMissingFileAndKeepsValidCompletedFile() async throws {
        let fixture = try await makeFixture(secondEpisode: true)
        let validURL = downloadsDirectory.appendingPathComponent("files/valid.mp3")
        try FileManager.default.createDirectory(at: validURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("valid".utf8).write(to: validURL)
        try await fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/valid.mp3", byteCount: 5)
        let missingID = try XCTUnwrap(fixture.secondEpisode?.id)
        try await fixture.store.recordDownload(episodeID: missingID, relativePath: "files/missing.mp3", byteCount: 7)

        let service = try makeService(library: fixture.store)
        service.restore(tasks: [])

        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloaded(relativePath: "files/valid.mp3"))
        XCTAssertEqual(service.items[missingID]?.state, .failed(.missingFile))
        XCTAssertNotNil(service.localURL(for: fixture.episode.id))
        XCTAssertNil(service.localURL(for: missingID))
    }

    @MainActor
    func testRestoreScansDownloadsOffMainActor() async throws {
        let fixture = try await makeFixture()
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
    func testTransportCancelAndStorageFullUseDistinctStates() async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let task = makeRestoredTask(for: fixture.episode, service: service)

        service.receiveCompletion(episodeID: fixture.episode.id, task: task, errorDescription: "offline", cancelled: false)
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
    func testRestoredBackgroundTaskDescriptionMapsOnlyItsScopedEpisode() async throws {
        let fixture = try await makeFixture()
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
    func testStartKeepsRestoredActiveTransferIdentity() async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let task = makeRestoredTask(for: fixture.episode, service: service)

        service.start(fixture.episode)
        service.receiveProgress(episodeID: fixture.episode.id, task: task, bytesWritten: 5, bytesExpected: 10)

        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloading(progress: 0.5))
    }

    @MainActor
    func testCancelledTransferCannotFinishOrFailRetriedTransfer() async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let oldTask = makeRestoredTask(for: fixture.episode, service: service)
        service.cancel(fixture.episode.id)
        service.retry(fixture.episode.id)
        service.start(fixture.episode)
        let staged = downloadsDirectory.appendingPathComponent("staging/obsolete.part")
        try Data("obsolete".utf8).write(to: staged)

        service.receiveProgress(episodeID: fixture.episode.id, task: oldTask, bytesWritten: 100, bytesExpected: 100)
        service.receiveCompletion(episodeID: fixture.episode.id, task: oldTask, errorDescription: "cancelled", cancelled: true)
        await service.receiveFinished(episodeID: fixture.episode.id, task: oldTask, stagedURL: staged, bytesExpected: 8)

        XCTAssertEqual(service.items[fixture.episode.id]?.state, .downloading(progress: 0))
        XCTAssertNil(fixture.store.snapshot.downloads[fixture.episode.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    @MainActor
    func testHTTPErrorBodyFromURLSessionIsNotCommitted() async throws {
        let fixture = try await makeFixture()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadErrorURLProtocol.self]
        let service = try DownloadService(
            library: fixture.store, directory: downloadsDirectory,
            sessionConfiguration: configuration, freeBytes: { 1_000_000 }
        )
        service.start(fixture.episode)

        let deadline = Date().addingTimeInterval(3)
        while service.items[fixture.episode.id]?.state != .failed(.httpStatus(code: 503)),
              Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .failed(.httpStatus(code: 503)))
        XCTAssertNil(fixture.store.snapshot.downloads[fixture.episode.id])
        XCTAssertNil(service.localURL(for: fixture.episode.id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: downloadsDirectory.appendingPathComponent("files"), includingPropertiesForKeys: nil
        ).isEmpty)
    }


    @MainActor
    private func makeFixture(
        secondEpisode: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil
    ) async throws -> (store: LibraryStore, episode: StoredEpisode, secondEpisode: StoredEpisode?) {
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: saveHook)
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
        guard case let .followed(feedID) = try await store.follow(podcast),
              let episode = store.episode(id: EpisodeID(feedID: feedID, guid: "one"))
        else {
            throw FixtureError.followFailed
        }
        return (store, episode, store.episode(id: EpisodeID(feedID: feedID, guid: "two")))
    }

    @MainActor
    private func makeRestoredTask(for episode: StoredEpisode, service: DownloadService) -> URLSessionDownloadTask {
        let task = URLSession(configuration: .ephemeral).downloadTask(with: episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: episode.id)
        service.restore(tasks: [task])
        return task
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

private final class DownloadErrorURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 503,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("Service unavailable".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class SaveHookControl: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false
    private var failedSaveCount = 0

    var shouldFail: Bool {
        lock.withLock {
            guard failing else { return false }
            failedSaveCount += 1
            return true
        }
    }

    var failureCount: Int {
        lock.withLock { failedSaveCount }
    }

    func setFailing(_ failing: Bool) {
        lock.withLock {
            self.failing = failing
        }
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
