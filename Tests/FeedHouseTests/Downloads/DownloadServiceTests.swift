import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore
// swiftlint:disable large_tuple line_length trailing_comma

final class DownloadServiceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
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

        let metadata = try XCTUnwrap(fixture.store.downloads[fixture.episode.id])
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
        let session = makeOfflineSession()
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

    /// AVPlayer opens a local file by its extension, so a download is named after the audio type the server sent
    /// when its enclosure URL has no audio extension. cdn.pod-rss.top serves `audio/mpeg` from extensionless URLs;
    /// saved as `.audio`, the file failed with "Cannot Open" (device library, 2 Dec).
    func testDownloadIsNamedForTheServersAudioTypeWhenTheURLHasNone() throws {
        let podRSS = try XCTUnwrap(URL(string:
            "https://cdn.pod-rss.top/episodes/PoJyNSfaA3cuJJHRWcab/ff3d5gru3thSNAC6HTup/1795368316451_87-bromance-full"))
        XCTAssertEqual(DownloadService.fileExtension(enclosureURL: podRSS, mimeType: "audio/mpeg"), "mp3")
        XCTAssertEqual(DownloadService.fileExtension(enclosureURL: podRSS, mimeType: "audio/x-m4a"), "m4a")
        // A URL that names its audio type keeps it, whatever the server says.
        let anchor = try XCTUnwrap(URL(string: "https://anchor.fm/s/8e1e5620/podcast/play/1/episode.m4a"))
        XCTAssertEqual(DownloadService.fileExtension(enclosureURL: anchor, mimeType: "application/octet-stream"), "m4a")
        // A script URL answered with audio is named for the audio.
        let script = try XCTUnwrap(URL(string: "https://example.com/play.php?id=7"))
        XCTAssertEqual(DownloadService.fileExtension(enclosureURL: script, mimeType: "audio/mpeg"), "mp3")
    }

    /// The system's background-events handler and the session's finish callback can arrive in either order;
    /// either way the handler runs once, only after the finished file is persisted.
    @MainActor
    func testBackgroundEventsCompletionWaitsForFinishedDownloadPersistenceInEitherOrder() async throws {
        try await assertBackgroundEventsCompletionWaitsForPersistence(handlerFirst: false)
        directory = try makeTemporaryDirectory()
        try await assertBackgroundEventsCompletionWaitsForPersistence(handlerFirst: true)
    }

    @MainActor
    private func assertBackgroundEventsCompletionWaitsForPersistence(handlerFirst: Bool) async throws {
        let fixture = try await makeFixture()
        let service = try makeService(library: fixture.store)
        let session = makeOfflineSession()
        let temporaryURL = directory.appendingPathComponent("finished.mp3")
        let audio = Data("finished in the background".utf8)
        try audio.write(to: temporaryURL)
        let task = session.downloadTask(with: fixture.episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        service.restore(tasks: [task])
        let completion = expectation(description: "background completion")
        var completionCount = 0
        let installHandler = {
            service.completeBackgroundEvents {
                completionCount += 1
                completion.fulfill()
            }
        }

        if handlerFirst { installHandler() }
        service.delegate.urlSession(session, downloadTask: task, didFinishDownloadingTo: temporaryURL)
        service.delegate.urlSessionDidFinishEvents(forBackgroundURLSession: session)
        if !handlerFirst { installHandler() }

        XCTAssertEqual(completionCount, 0)
        await fulfillment(of: [completion], timeout: 1)
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(service.localURL(for: fixture.episode.id))), audio)
    }

    @MainActor
    func testFailedReplacementRetainsPriorDownloadAndRemovesNewFile() async throws {
        let saveControl = SaveFailureSwitch()
        let fixture = try await makeFixture(saveHook: saveControl.check)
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
        XCTAssertGreaterThan(saveControl.failureCount, 0)
    }

    @MainActor
    func testRemoveDownloadRestoresFileWhenRecordRemovalSaveFails() async throws {
        let saveControl = SaveFailureSwitch()
        let fixture = try await makeFixture(saveHook: saveControl.check)
        let oldURL = downloadsDirectory.appendingPathComponent("files/remove.mp3")
        try FileManager.default.createDirectory(at: oldURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("remove".utf8).write(to: oldURL)
        try await fixture.store.recordDownload(episodeID: fixture.episode.id, relativePath: "files/remove.mp3", byteCount: 6)
        let service = try makeService(library: fixture.store)
        saveControl.setFailing(true)

        await service.remove(fixture.episode.id)

        XCTAssertEqual(fixture.store.downloads[fixture.episode.id], DownloadMetadata(relativePath: "files/remove.mp3", byteCount: 6))
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try Data(contentsOf: oldURL), Data("remove".utf8))

        saveControl.setFailing(false)
        await service.remove(fixture.episode.id)
        XCTAssertNil(fixture.store.downloads[fixture.episode.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
    }

    @MainActor
    func testRemovingAFeedsDownloadsKeepsTheKeptEpisodeAndOtherFeeds() async throws {
        let fixture = try await makeFixture(secondEpisode: true)
        let store = fixture.store
        let feedID = fixture.episode.id.feedID
        let third = Episode(guid: "three", title: "Three", enclosureURL: URL(string: "https://example.com/three.mp3")!)
        let url = URL(string: "https://example.com/feed.xml")!
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(Podcast(requestedURL: url, effectiveURL: url, title: "Downloads", episodes: [
                Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!),
                Episode(guid: "two", title: "Two", enclosureURL: URL(string: "https://example.com/two.mp3")!),
                third,
            ]), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        let otherURL = URL(string: "https://example.com/other.xml")!
        let otherFeed = try await store.followNew(Podcast(
            requestedURL: otherURL, effectiveURL: otherURL, title: "Other",
            episodes: [Episode(guid: "o", title: "O", enclosureURL: URL(string: "https://example.com/o.mp3")!)]
        ))
        let first = fixture.episode.id
        let second = try XCTUnwrap(fixture.secondEpisode?.id)
        let thirdID = EpisodeID(feedID: feedID, guid: "three")
        let other = EpisodeID(feedID: otherFeed, guid: "o")
        for id in [first, second, thirdID, other] {
            let path = "files/\(id.guid).mp3"
            let fileURL = downloadsDirectory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: fileURL)
            try await store.recordDownload(episodeID: id, relativePath: path, byteCount: 1)
        }
        let service = try makeService(library: store)

        await service.removeDownloads(inFeed: feedID, keeping: [second])

        XCTAssertEqual(Set(store.downloads.keys), [second, other])
        XCTAssertNil(service.items[first])
        XCTAssertNil(service.items[thirdID])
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
        let service = try makeDownloadService(
            library: fixture.store, directory: downloadsDirectory,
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

        let noSpace = try makeDownloadService(
            library: fixture.store, directory: directory.appendingPathComponent("no-space"), freeBytes: { 0 }
        )
        noSpace.start(fixture.episode)
        XCTAssertEqual(noSpace.items[fixture.episode.id]?.state, .failed(.storageFull))
    }

    @MainActor
    func testRestoredBackgroundTaskDescriptionMapsOnlyItsScopedEpisode() async throws {
        let fixture = try await makeFixture()
        let session = makeOfflineSession()
        let valid = session.downloadTask(with: fixture.episode.enclosureURL)
        valid.taskDescription = DownloadService.taskDescription(for: fixture.episode.id)
        let unknownID = EpisodeID(feedID: FeedID(rawValue: "other-feed"), guid: "other-guid")
        let invalid = session.downloadTask(with: fixture.episode.enclosureURL)
        invalid.taskDescription = DownloadService.taskDescription(for: unknownID)
        let malformed = session.downloadTask(with: fixture.episode.enclosureURL)
        malformed.taskDescription = "not-a-feedhouse-download"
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
        XCTAssertNil(fixture.store.downloads[fixture.episode.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    @MainActor
    func testHTTPErrorBodyFromURLSessionIsNotCommitted() async throws {
        let fixture = try await makeFixture()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadErrorURLProtocol.self]
        let service = try makeDownloadService(
            library: fixture.store, directory: downloadsDirectory, configuration: configuration
        )
        service.start(fixture.episode)

        // Wait for the transfer to settle, whichever way it ends.
        await waitUntil {
            switch service.items[fixture.episode.id]?.state {
            case nil, .queued?, .downloading?: false
            default: true
            }
        }
        XCTAssertEqual(service.items[fixture.episode.id]?.state, .failed(.httpStatus(code: 503)))
        XCTAssertNil(fixture.store.downloads[fixture.episode.id])
        XCTAssertNil(service.localURL(for: fixture.episode.id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(
            at: downloadsDirectory.appendingPathComponent("files"), includingPropertiesForKeys: nil
        ).isEmpty)
    }


    @MainActor
    func testStorageBlockedDownloadsResumeOnlyAfterSpaceIsFreed() async throws {
        let fixture = try await makeFixture()
        let episodeID = fixture.episode.id
        let free = FreeBytes(100)
        let service = try makeDownloadService(
            library: fixture.store, directory: downloadsDirectory, freeBytes: { free.value }
        )
        try await service.applyFixture(.failed(.storageFull), to: fixture.episode)

        free.value = 10_000
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertEqual(service.items[episodeID]?.state, .failed(.storageFull), "first sighting records the baseline")
        free.value = 10_400
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertEqual(service.items[episodeID]?.state, .failed(.storageFull))
        free.value = 10_600
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertNotEqual(service.items[episodeID]?.state, .failed(.storageFull))
        service.cancel(episodeID)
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
        let feedID = try await store.followNew(podcast)
        let episode = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "one")))
        return (store, episode, store.episode(id: EpisodeID(feedID: feedID, guid: "two")))
    }

    @MainActor
    private func makeRestoredTask(for episode: StoredEpisode, service: DownloadService) -> URLSessionDownloadTask {
        let task = makeOfflineSession().downloadTask(with: episode.enclosureURL)
        task.taskDescription = DownloadService.taskDescription(for: episode.id)
        service.restore(tasks: [task])
        return task
    }

    @MainActor
    private func makeService(library: LibraryStore) throws -> DownloadService {
        try makeDownloadService(library: library, directory: downloadsDirectory)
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

private final class FreeBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64

    init(_ bytes: Int64) { self.bytes = bytes }

    var value: Int64 {
        get { lock.withLock { bytes } }
        set { lock.withLock { bytes = newValue } }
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

// swiftlint:enable large_tuple line_length trailing_comma
