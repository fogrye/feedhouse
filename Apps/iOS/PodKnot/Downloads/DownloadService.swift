@preconcurrency import Foundation
import Observation
import PodKnotCore
// swiftlint:disable file_length type_body_length

private struct DownloadReconciliation: Sendable {
    let items: [EpisodeID: DownloadSnapshot]
    let storageSummary: StorageSummary
    let unreferencedFiles: [URL]
}

@MainActor
@Observable
final class DownloadService {
    static let backgroundSessionIdentifier = "xyz.kuvshynov.PodKnot.next.downloads"

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let fileManager: FileManager
    @ObservationIgnored private let rootDirectory: URL
    @ObservationIgnored private let filesDirectory: URL
    @ObservationIgnored private let stagingDirectory: URL
    @ObservationIgnored private let removalDirectory: URL
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored let delegate: DownloadSessionDelegate
    @ObservationIgnored private let freeBytesProvider: @Sendable () -> Int64
    @ObservationIgnored private var tasks: [EpisodeID: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var backgroundEventsCompletion: (() -> Void)?
    @ObservationIgnored private var backgroundEventsFinished = false
    @ObservationIgnored private var episodeOperations: [EpisodeID: (sequence: UInt64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var operationSequence: UInt64 = 0

    private(set) var items: [EpisodeID: DownloadSnapshot] = [:]
    private(set) var storageSummary: StorageSummary
    private(set) var unreferencedFiles: [URL] = []
    private(set) var invalidTaskCount = 0

    init(
        library: LibraryStore,
        directory: URL? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        freeBytes: (@Sendable () -> Int64)? = nil
    ) throws {
        let fileManager = FileManager.default
        let rootDirectory = try directory ?? fileManager
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        let filesDirectory = rootDirectory.appendingPathComponent("files", isDirectory: true)
        let stagingDirectory = rootDirectory.appendingPathComponent("staging", isDirectory: true)
        let removalDirectory = rootDirectory.appendingPathComponent("removing", isDirectory: true)
        try fileManager.createDirectory(at: filesDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: removalDirectory, withIntermediateDirectories: true)

        let freeBytesProvider = freeBytes ?? { [rootDirectory] in
            (try? rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
                .map { Int64($0) } ?? 0
        }
        let delegate = DownloadSessionDelegate(stagingDirectory: stagingDirectory, fileManager: fileManager)
        let configuration: URLSessionConfiguration
        if let sessionConfiguration {
            configuration = sessionConfiguration
        } else {
            configuration = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
        }

        self.library = library
        self.fileManager = fileManager
        self.rootDirectory = rootDirectory
        self.filesDirectory = filesDirectory
        self.stagingDirectory = stagingDirectory
        self.removalDirectory = removalDirectory
        self.freeBytesProvider = freeBytesProvider
        self.delegate = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        storageSummary = StorageSummary(downloadedBytes: 0, freeBytes: 0)
        delegate.bind(self)
    }

    func start(_ episode: StoredEpisode) {
        guard episodeOperations[episode.id] == nil else { return }
        if let localURL = localURL(for: episode.id), let metadata = library.snapshot.downloads[episode.id] {
            publish(
                episode.id,
                state: .downloaded(relativePath: metadata.relativePath),
                bytesWritten: metadata.byteCount,
                bytesExpected: metadata.byteCount,
                localURL: localURL
            )
            refreshStorageSummary()
            return
        }
        guard freeBytesProvider() > 0 else {
            publish(episode.id, state: .failed(.storageFull))
            refreshStorageSummary()
            return
        }

        let task = session.downloadTask(with: episode.enclosureURL)
        task.taskDescription = Self.taskDescription(for: episode.id)
        tasks[episode.id] = task
        publish(episode.id, state: .queued)
        task.resume()
        publish(episode.id, state: .downloading(progress: 0))
        refreshStorageSummary()
    }

    func cancel(_ episodeID: EpisodeID) {
        tasks.removeValue(forKey: episodeID)?.cancel()
        publish(episodeID, state: .cancelled)
    }

    func retry(_ episodeID: EpisodeID) {
        guard episodeOperations[episodeID] == nil else { return }
        guard let episode = library.episode(id: episodeID) else {
            publish(episodeID, state: .failed(.invalidTaskIdentity))
            return
        }
        start(episode)
    }

    func remove(_ episodeID: EpisodeID) async {
        await serialize(episodeID) { await self.removeFileAndMetadata(episodeID) }
    }

    private func removeFileAndMetadata(_ episodeID: EpisodeID) async {
        tasks.removeValue(forKey: episodeID)?.cancel()
        guard let metadata = library.snapshot.downloads[episodeID] else {
            items.removeValue(forKey: episodeID)
            refreshStorageSummary()
            return
        }

        guard let localURL = fileURL(for: metadata.relativePath), fileExists(at: localURL) else {
            do {
                try await library.removeDownload(episodeID: episodeID)
                items.removeValue(forKey: episodeID)
            } catch {
                publish(episodeID, state: .failed(.persistence))
            }
            refreshStorageSummary()
            refreshUnreferencedFiles()
            return
        }

        let stagedURL = removalDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("removing")
        do {
            try fileManager.moveItem(at: localURL, to: stagedURL)
        } catch {
            publish(episodeID, state: .failed(failure(for: error)))
            return
        }

        do {
            try await library.removeDownload(episodeID: episodeID)
        } catch {
            do {
                try fileManager.moveItem(at: stagedURL, to: localURL)
            } catch {
                // The mapping is intentionally unchanged; a missing rollback file is not playable.
            }
            publish(episodeID, state: .failed(.persistence))
            refreshStorageSummary()
            refreshUnreferencedFiles()
            return
        }

        do {
            try fileManager.removeItem(at: stagedURL)
            items.removeValue(forKey: episodeID)
        } catch {
            publish(episodeID, state: .failed(.persistence))
        }
        refreshStorageSummary()
        refreshUnreferencedFiles()
    }

    private func serialize(
        _ episodeID: EpisodeID,
        _ action: @escaping @MainActor () async -> Void
    ) async {
        let predecessor = episodeOperations[episodeID]?.task
        operationSequence &+= 1
        let sequence = operationSequence
        let task = Task {
            await predecessor?.value
            await action()
            if episodeOperations[episodeID]?.sequence == sequence {
                episodeOperations.removeValue(forKey: episodeID)
            }
        }
        episodeOperations[episodeID] = (sequence, task)
        await task.value
    }

    func restore() {
        let downloads = library.snapshot.downloads
        let rootDirectory = rootDirectory
        let filesDirectory = filesDirectory
        let stagingDirectory = stagingDirectory
        let removalDirectory = removalDirectory
        let freeBytesProvider = freeBytesProvider
        let reconciliation = Task.detached(priority: .utility) {
            Self.reconcile(
                downloads: downloads,
                rootDirectory: rootDirectory,
                directories: [filesDirectory, stagingDirectory, removalDirectory],
                freeBytesProvider: freeBytesProvider
            )
        }
        session.getAllTasks { [weak self] restoredTasks in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.apply(await reconciliation.value)
                self.restoreTaskStates(restoredTasks)
            }
        }
    }

    func completeBackgroundEvents(_ completion: @escaping () -> Void) {
        backgroundEventsCompletion = completion
        completeBackgroundEventsIfReady()
    }

    func localURL(for episodeID: EpisodeID) -> URL? {
        guard let metadata = library.snapshot.downloads[episodeID],
              let url = fileURL(for: metadata.relativePath),
              fileExists(at: url)
        else {
            return nil
        }
        return url
    }

    func restore(tasks restoredTasks: [URLSessionTask]) {
        reconcileStoredDownloads()
        restoreTaskStates(restoredTasks)
    }

    private func restoreTaskStates(_ restoredTasks: [URLSessionTask]) {
        for task in restoredTasks {
            guard let episodeID = Self.episodeID(from: task.taskDescription) else {
                invalidTaskCount += 1
                continue
            }
            guard library.episode(id: episodeID) != nil,
                  let downloadTask = task as? URLSessionDownloadTask
            else {
                publish(episodeID, state: .failed(.invalidTaskIdentity))
                continue
            }

            tasks[episodeID] = downloadTask
            switch task.state {
            case .running:
                let restoredProgress = progress(
                    task.countOfBytesReceived,
                    expected: task.countOfBytesExpectedToReceive
                )
                publish(
                    episodeID,
                    state: .downloading(progress: restoredProgress),
                    bytesWritten: task.countOfBytesReceived,
                    bytesExpected: task.countOfBytesExpectedToReceive
                )
            case .suspended:
                publish(
                    episodeID,
                    state: .queued,
                    bytesWritten: task.countOfBytesReceived,
                    bytesExpected: task.countOfBytesExpectedToReceive
                )
            case .canceling:
                publish(episodeID, state: .cancelled)
            case .completed:
                break
            @unknown default:
                publish(episodeID, state: .failed(.invalidTaskIdentity))
            }
        }
    }

    func receiveProgress(episodeID: EpisodeID, bytesWritten: Int64, bytesExpected: Int64) {
        guard episodeOperations[episodeID] == nil else { return }
        guard library.episode(id: episodeID) != nil else {
            publish(episodeID, state: .failed(.invalidTaskIdentity))
            return
        }
        publish(
            episodeID,
            state: .downloading(progress: progress(bytesWritten, expected: bytesExpected)),
            bytesWritten: bytesWritten,
            bytesExpected: bytesExpected
        )
    }

    func receiveFinished(episodeID: EpisodeID, stagedURL: URL, bytesExpected: Int64) async {
        await serialize(episodeID) {
            await self.finishFileAndMetadata(
                episodeID: episodeID, stagedURL: stagedURL, bytesExpected: bytesExpected
            )
        }
    }

    private func finishFileAndMetadata(
        episodeID: EpisodeID,
        stagedURL: URL,
        bytesExpected: Int64
    ) async {
        tasks.removeValue(forKey: episodeID)
        guard library.episode(id: episodeID) != nil else {
            publish(episodeID, state: .failed(.invalidTaskIdentity))
            refreshUnreferencedFiles()
            return
        }
        guard fileExists(at: stagedURL) else {
            publish(episodeID, state: .failed(.missingFile))
            refreshUnreferencedFiles()
            return
        }

        let previousMetadata = library.snapshot.downloads[episodeID]
        let byteCount = fileSize(at: stagedURL)
        let relativePath = "files/\(UUID().uuidString.lowercased()).\(fileExtension(for: episodeID))"
        guard let finalURL = fileURL(for: relativePath) else {
            publish(episodeID, state: .failed(.persistence))
            refreshUnreferencedFiles()
            return
        }

        do {
            try fileManager.moveItem(at: stagedURL, to: finalURL)
        } catch {
            publish(episodeID, state: .failed(failure(for: error)))
            refreshUnreferencedFiles()
            return
        }

        do {
            try await library.recordDownload(episodeID: episodeID, relativePath: relativePath, byteCount: byteCount)
        } catch {
            do {
                try fileManager.removeItem(at: finalURL)
            } catch {
                refreshUnreferencedFiles()
            }
            if let previousMetadata,
               let previousURL = fileURL(for: previousMetadata.relativePath),
               fileExists(at: previousURL) {
                publish(
                    episodeID,
                    state: .downloaded(relativePath: previousMetadata.relativePath),
                    bytesWritten: previousMetadata.byteCount,
                    bytesExpected: previousMetadata.byteCount,
                    localURL: previousURL
                )
            } else {
                publish(
                    episodeID,
                    state: .failed(.persistence),
                    bytesWritten: byteCount,
                    bytesExpected: bytesExpected
                )
            }
            refreshStorageSummary()
            refreshUnreferencedFiles()
            return
        }

        publish(
            episodeID,
            state: .downloaded(relativePath: relativePath),
            bytesWritten: byteCount,
            bytesExpected: max(bytesExpected, byteCount),
            localURL: finalURL
        )
        refreshStorageSummary()
        refreshUnreferencedFiles()
    }

    func receiveFailure(episodeID: EpisodeID, failure: DownloadFailure) {
        guard episodeOperations[episodeID] == nil else { return }
        tasks.removeValue(forKey: episodeID)
        publish(episodeID, state: .failed(failure))
        refreshStorageSummary()
        refreshUnreferencedFiles()
    }

    func receiveCompletion(episodeID: EpisodeID, errorDescription: String?, cancelled: Bool) {
        guard episodeOperations[episodeID] == nil else { return }
        tasks.removeValue(forKey: episodeID)
        guard let errorDescription else { return }
        publish(episodeID, state: cancelled ? .cancelled : .failed(.transport(message: errorDescription)))
    }

#if DEBUG
    func applyFixture(_ fixture: DownloadFixtureState, to episode: StoredEpisode) async throws {
        switch fixture {
        case let .downloading(bytesWritten, bytesExpected):
            receiveProgress(episodeID: episode.id, bytesWritten: bytesWritten, bytesExpected: bytesExpected)
        case let .failed(failure):
            receiveFailure(episodeID: episode.id, failure: failure)
        case .cancelled:
            publish(episode.id, state: .cancelled)
        case let .downloaded(data):
            let stagedURL = stagingDirectory
                .appendingPathComponent(UUID().uuidString.lowercased())
                .appendingPathExtension("part")
            try data.write(to: stagedURL, options: .atomic)
            await receiveFinished(episodeID: episode.id, stagedURL: stagedURL, bytesExpected: Int64(data.count))
        }
    }
#endif

    fileprivate func receiveInvalidTask() {
        invalidTaskCount += 1
    }

    fileprivate func finishBackgroundEvents() {
        backgroundEventsFinished = true
        completeBackgroundEventsIfReady()
    }

    private func completeBackgroundEventsIfReady() {
        guard backgroundEventsFinished, let completion = backgroundEventsCompletion else {
            return
        }
        backgroundEventsFinished = false
        backgroundEventsCompletion = nil
        completion()
    }

    private func reconcileStoredDownloads() {
        apply(Self.reconcile(
            downloads: library.snapshot.downloads,
            rootDirectory: rootDirectory,
            directories: [filesDirectory, stagingDirectory, removalDirectory],
            freeBytesProvider: freeBytesProvider
        ))
    }

    private func apply(_ reconciliation: DownloadReconciliation) {
        let validEpisodeIDs = Set(library.snapshot.downloads.keys)
        let restoredItems = reconciliation.items.filter { episodeID, _ in
            validEpisodeIDs.contains(episodeID)
        }
        items = restoredItems.merging(items) { _, current in current }
        storageSummary = reconciliation.storageSummary
        unreferencedFiles = reconciliation.unreferencedFiles
    }

    nonisolated private static func reconcile(
        downloads: [EpisodeID: DownloadMetadata],
        rootDirectory: URL,
        directories: [URL],
        freeBytesProvider: @Sendable () -> Int64
    ) -> DownloadReconciliation {
        var items: [EpisodeID: DownloadSnapshot] = [:]
        var downloadedBytes: Int64 = 0
        for (episodeID, metadata) in downloads {
            guard let url = fileURL(for: metadata.relativePath, rootDirectory: rootDirectory),
                  isRegularFile(at: url)
            else {
                items[episodeID] = DownloadSnapshot(
                    episodeID: episodeID,
                    state: .failed(.missingFile),
                    bytesWritten: metadata.byteCount,
                    bytesExpected: metadata.byteCount,
                    localURL: nil
                )
                continue
            }
            downloadedBytes += metadata.byteCount
            items[episodeID] = DownloadSnapshot(
                episodeID: episodeID,
                state: .downloaded(relativePath: metadata.relativePath),
                bytesWritten: metadata.byteCount,
                bytesExpected: metadata.byteCount,
                localURL: url
            )
        }

        let referenced = Set(downloads.values.compactMap {
            fileURL(for: $0.relativePath, rootDirectory: rootDirectory)?.standardizedFileURL
        })
        let unreferencedFiles = directories.flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ))?.filter {
                !referenced.contains($0.standardizedFileURL) && isRegularFile(at: $0)
            } ?? []
        }.sorted { $0.path < $1.path }

        return DownloadReconciliation(
            items: items,
            storageSummary: StorageSummary(
                downloadedBytes: downloadedBytes,
                freeBytes: freeBytesProvider()
            ),
            unreferencedFiles: unreferencedFiles
        )
    }

    nonisolated private static func fileURL(for relativePath: String, rootDirectory: URL) -> URL? {
        guard isRelativePath(relativePath),
              relativePath.split(separator: "/").first == "files"
        else {
            return nil
        }
        let url = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(rootDirectory.standardizedFileURL.path + "/") else {
            return nil
        }
        return url
    }

    nonisolated private static func isRegularFile(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func publish(
        _ episodeID: EpisodeID,
        state: DownloadItemState,
        bytesWritten: Int64? = nil,
        bytesExpected: Int64? = nil,
        localURL: URL? = nil
    ) {
        let previous = items[episodeID]
        items[episodeID] = DownloadSnapshot(
            episodeID: episodeID,
            state: state,
            bytesWritten: bytesWritten ?? previous?.bytesWritten ?? 0,
            bytesExpected: bytesExpected ?? previous?.bytesExpected ?? -1,
            localURL: localURL
        )
    }

    private func refreshStorageSummary() {
        let downloadedBytes = library.snapshot.downloads.reduce(into: Int64(0)) { total, entry in
            if let url = fileURL(for: entry.value.relativePath), fileExists(at: url) {
                total += entry.value.byteCount
            }
        }
        storageSummary = StorageSummary(downloadedBytes: downloadedBytes, freeBytes: freeBytesProvider())
    }

    private func refreshUnreferencedFiles() {
        let referenced = Set(library.snapshot.downloads.values.compactMap { metadata in
            fileURL(for: metadata.relativePath)?.standardizedFileURL
        })
        let directories = [filesDirectory, stagingDirectory, removalDirectory]
        unreferencedFiles = directories.flatMap { directory in
            (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ))?.filter { url in
                !referenced.contains(url.standardizedFileURL) && fileExists(at: url)
            } ?? []
        }.sorted { $0.path < $1.path }
    }

    private func fileURL(for relativePath: String) -> URL? {
        guard Self.isRelativePath(relativePath),
              relativePath.split(separator: "/").first == "files"
        else {
            return nil
        }
        let url = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(rootDirectory.standardizedFileURL.path + "/") else {
            return nil
        }
        return url
    }

    private func fileExtension(for episodeID: EpisodeID) -> String {
        guard let ext = library.episode(id: episodeID)?.enclosureURL.pathExtension, !ext.isEmpty else {
            return "audio"
        }
        return ext
    }

    private func fileExists(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    private func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func progress(_ written: Int64, expected: Int64) -> Double {
        guard expected > 0 else { return 0 }
        return min(max(Double(written) / Double(expected), 0), 1)
    }

    private func failure(for error: Error) -> DownloadFailure {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError {
            return .storageFull
        }
        return .persistence
    }

    nonisolated static func taskDescription(for episodeID: EpisodeID) -> String {
        let data = try? JSONEncoder().encode(episodeID)
        return "podknot.download.\(data?.base64EncodedString() ?? "")"
    }

    nonisolated static func episodeID(from taskDescription: String?) -> EpisodeID? {
        guard let taskDescription,
              taskDescription.hasPrefix("podknot.download."),
              let data = Data(base64Encoded: String(taskDescription.dropFirst("podknot.download.".count)))
        else {
            return nil
        }
        return try? JSONDecoder().decode(EpisodeID.self, from: data)
    }

    nonisolated private static func isRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }
}

// URLSession invokes this delegate serially, including all FileManager access.
// Its shared mutable state is locked; staged-file persistence drains on MainActor first.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let stagingDirectory: URL
    private let fileManager: FileManager
    private let serviceLock = NSLock()
    private weak var service: DownloadService?
    private var pendingFinishedDownloads = 0
    private var backgroundEventsFinished = false

    init(stagingDirectory: URL, fileManager: FileManager) {
        self.stagingDirectory = stagingDirectory
        self.fileManager = fileManager
    }

    func bind(_ service: DownloadService) {
        serviceLock.lock()
        self.service = service
        serviceLock.unlock()
    }

    func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData _: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let episodeID = DownloadService.episodeID(from: downloadTask.taskDescription) else {
            dispatch { $0.receiveInvalidTask() }
            return
        }
        dispatch {
            $0.receiveProgress(
                episodeID: episodeID,
                bytesWritten: totalBytesWritten,
                bytesExpected: totalBytesExpectedToWrite
            )
        }
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let episodeID = DownloadService.episodeID(from: downloadTask.taskDescription) else {
            dispatch { $0.receiveInvalidTask() }
            return
        }

        let stagedURL = stagingDirectory
            .appendingPathComponent(UUID().uuidString.lowercased())
            .appendingPathExtension("part")
        do {
            try fileManager.moveItem(at: location, to: stagedURL)
        } catch {
            let error = error as NSError
            let isStorageFull = error.domain == NSCocoaErrorDomain &&
                error.code == NSFileWriteOutOfSpaceError
            let failure: DownloadFailure = isStorageFull ? .storageFull : .persistence
            dispatch { $0.receiveFailure(episodeID: episodeID, failure: failure) }
            return
        }

        let bytesExpected = downloadTask.countOfBytesExpectedToReceive
        dispatchFinished {
            await $0.receiveFinished(
                episodeID: episodeID,
                stagedURL: stagedURL,
                bytesExpected: bytesExpected
            )
        }
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError completionError: Error?) {
        guard let completionError else { return }
        guard let episodeID = DownloadService.episodeID(from: task.taskDescription) else {
            dispatch { $0.receiveInvalidTask() }
            return
        }
        let nsError = completionError as NSError
        let errorDescription = nsError.localizedDescription
        let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        dispatch {
            $0.receiveCompletion(
                episodeID: episodeID,
                errorDescription: errorDescription,
                cancelled: cancelled
            )
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        guard markBackgroundEventsFinishedIfDrained() else { return }
        dispatch { $0.finishBackgroundEvents() }
    }

    private func dispatch(_ action: @escaping @MainActor @Sendable (DownloadService) -> Void) {
        serviceLock.lock()
        let service = service
        serviceLock.unlock()
        Task { @MainActor [weak service] in
            guard let service else { return }
            action(service)
        }
    }

    private func dispatchFinished(
        _ action: @escaping @MainActor @Sendable (DownloadService) async -> Void
    ) {
        serviceLock.lock()
        pendingFinishedDownloads += 1
        let service = service
        serviceLock.unlock()
        Task { @MainActor [weak self, weak service] in
            guard let self else { return }
            if let service {
                await action(service)
                if self.finishDownloadIfDrained() {
                    service.finishBackgroundEvents()
                }
            } else {
                _ = self.finishDownloadIfDrained()
            }
        }
    }

    private func markBackgroundEventsFinishedIfDrained() -> Bool {
        serviceLock.lock()
        backgroundEventsFinished = true
        let isDrained = pendingFinishedDownloads == 0
        if isDrained {
            backgroundEventsFinished = false
        }
        serviceLock.unlock()
        return isDrained
    }

    private func finishDownloadIfDrained() -> Bool {
        serviceLock.lock()
        pendingFinishedDownloads -= 1
        let isDrained = pendingFinishedDownloads == 0 && backgroundEventsFinished
        if isDrained {
            backgroundEventsFinished = false
        }
        serviceLock.unlock()
        return isDrained
    }
}
// swiftlint:enable file_length type_body_length
