@preconcurrency import Foundation
import Observation
import OSLog
import FeedHouseCore
import UniformTypeIdentifiers
// swiftlint:disable file_length type_body_length

@MainActor
@Observable
final class DownloadService {
    static let backgroundSessionIdentifier = "\(AppIdentifier.base).downloads"

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let filesystem: DownloadFilesystem
    @ObservationIgnored private let freeBytesProvider: @Sendable () -> Int64
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored let delegate: DownloadSessionDelegate
    @ObservationIgnored private var tasks: [EpisodeID: URLSessionDownloadTask] = [:]
    /// Megaphone enclosures being resolved to their session before a transfer starts.
    @ObservationIgnored private var resolutions: [EpisodeID: Task<Void, Never>] = [:]
    @ObservationIgnored private let resolveMegaphone: MegaphoneResolution
    @ObservationIgnored private var generations: [EpisodeID: UInt64] = [:]
    @ObservationIgnored private var backgroundEventsCompletions: [() -> Void] = []
    @ObservationIgnored private var backgroundEventsFinished = false
    @ObservationIgnored private var episodeOperations: [EpisodeID: (sequence: UInt64, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var operationSequence: UInt64 = 0
    @ObservationIgnored private var storageBlockedFreeBytes: Int64?

    private(set) var items: [EpisodeID: DownloadSnapshot] = [:]
    private(set) var storageSummary: StorageSummary
    private(set) var unreferencedFiles: [URL] = []
    private(set) var invalidTaskCount = 0

    init(
        library: LibraryStore,
        directory: URL? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        freeBytes: (@Sendable () -> Int64)? = nil,
        resolveMegaphone: @escaping MegaphoneResolution = MegaphoneSessions.live
    ) throws {
        let fileManager = FileManager.default
        let rootDirectory = try directory ?? fileManager
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Downloads", isDirectory: true)
        let freeBytesProvider = freeBytes ?? { [rootDirectory] in
            #if os(watchOS)
            (try? rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
                .volumeAvailableCapacity.map { Int64($0) } ?? 0
            #else
            (try? rootDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
                .map { Int64($0) } ?? 0
            #endif
        }
        let filesystem = try DownloadFilesystem(rootDirectory: rootDirectory, freeBytesProvider: freeBytesProvider)

        let delegate = DownloadSessionDelegate(filesystem: filesystem)
        let configuration: URLSessionConfiguration
        if let sessionConfiguration {
            configuration = sessionConfiguration
        } else {
            configuration = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            configuration.isDiscretionary = false
            configuration.sessionSendsLaunchEvents = true
        }

        self.library = library
        self.filesystem = filesystem
        self.freeBytesProvider = freeBytesProvider
        self.delegate = delegate
        self.resolveMegaphone = resolveMegaphone
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        storageSummary = StorageSummary(downloadedBytes: 0, freeBytes: 0)
        delegate.bind(self)
    }

    /// `allowsCellular: false` keeps the transfer waiting until Wi-Fi; automatic downloads use it for Wi-Fi only.
    /// A Megaphone enclosure is resolved to its session first and the transfer downloads that session's file, whose
    /// ad map is saved beside it; when resolving fails the enclosure itself downloads, with no map.
    func start(_ episode: StoredEpisode, allowsCellular: Bool = true) {
        guard tasks[episode.id] == nil, resolutions[episode.id] == nil, episodeOperations[episode.id] == nil else { return }
        if let localURL = localURL(for: episode.id), let metadata = library.downloads[episode.id] {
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

        generations[episode.id, default: 0] &+= 1
        let enclosure = episode.enclosureURL
        guard MegaphoneResolver.mightBeMegaphone(enclosure) else {
            begin(episode.id, from: enclosure, map: nil, allowsCellular: allowsCellular)
            return
        }
        let episodeID = episode.id
        let generation = generations[episodeID, default: 0]
        publish(episodeID, state: .queued)
        resolutions[episodeID] = Task { [weak self, resolveMegaphone] in
            let session = await resolveMegaphone(enclosure)
            // Cancelling or removing the download meanwhile moved the generation on.
            guard let self, self.generations[episodeID] == generation else { return }
            self.resolutions.removeValue(forKey: episodeID)
            self.begin(episodeID, from: session?.sessionURL ?? enclosure, map: session?.map, allowsCellular: allowsCellular)
        }
        refreshStorageSummary()
    }

    private func begin(_ episodeID: EpisodeID, from url: URL, map: MegaphoneAdMap?, allowsCellular: Bool) {
        var request = URLRequest(url: url)
        request.allowsCellularAccess = allowsCellular
        let task = session.downloadTask(with: request)
        // The map travels with the transfer, which a background session can finish after the app was relaunched.
        task.taskDescription = Self.taskDescription(for: episodeID, map: map)
        tasks[episodeID] = task
        publish(episodeID, state: .queued)
        task.resume()
        publish(episodeID, state: .downloading(progress: 0))
        refreshStorageSummary()
    }

    func cancel(_ episodeID: EpisodeID) {
        generations[episodeID, default: 0] &+= 1
        resolutions.removeValue(forKey: episodeID)?.cancel()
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

    /// Restarts downloads that stopped for lack of space once free space has grown by `minimumFreedBytes`
    /// since they were first seen blocked, so a still-full device isn't retried over and over.
    func resumeStorageBlocked(minimumFreedBytes: Int64) {
        refreshStorageSummary()
        let blocked = items.values.filter { $0.state == .failed(.storageFull) }.map(\.episodeID)
        guard !blocked.isEmpty else {
            storageBlockedFreeBytes = nil
            return
        }
        let free = storageSummary.freeBytes
        guard let baseline = storageBlockedFreeBytes else {
            storageBlockedFreeBytes = free
            return
        }
        guard free - baseline >= minimumFreedBytes else {
            storageBlockedFreeBytes = min(baseline, free)
            return
        }
        storageBlockedFreeBytes = nil
        for episodeID in blocked { retry(episodeID) }
    }

    func downloadedAt(_ episodeID: EpisodeID) -> Date? {
        library.downloads[episodeID].flatMap { filesystem.creationDate(for: $0.relativePath) }
    }

    func remove(_ episodeID: EpisodeID) async {
        generations[episodeID, default: 0] &+= 1
        resolutions.removeValue(forKey: episodeID)?.cancel()
        tasks.removeValue(forKey: episodeID)?.cancel()
        await serialize(episodeID) { await self.removeFileAndMetadata(episodeID) }
    }

    /// Cancels and removes every download of `feedID` except `kept` (the playing episode and Up Next).
    func removeDownloads(inFeed feedID: FeedID, keeping kept: Set<EpisodeID>) async {
        let ids = Set(items.keys).union(library.downloads.keys)
            .filter { $0.feedID == feedID && !kept.contains($0) }
        for id in ids { await remove(id) }
    }

    private func removeFileAndMetadata(_ episodeID: EpisodeID) async {
        guard let metadata = library.downloads[episodeID] else {
            items.removeValue(forKey: episodeID)
            refreshStorageSummary()
            return
        }

        guard let localURL = filesystem.fileURL(for: metadata.relativePath), filesystem.isRegularFile(at: localURL) else {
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

        let stagedURL: URL
        do {
            stagedURL = try await Task.detached { [filesystem] in
                try filesystem.stageRemoval(of: localURL)
            }.value
        } catch {
            publish(episodeID, state: .failed(failure(for: error)))
            return
        }

        do {
            try await library.removeDownload(episodeID: episodeID)
        } catch {
            await Task.detached { [filesystem] in
                filesystem.rollbackRemoval(from: stagedURL, to: localURL)
            }.value
            publish(episodeID, state: .failed(.persistence))
            refreshStorageSummary()
            refreshUnreferencedFiles()
            return
        }

        do {
            try await Task.detached { [filesystem] in try filesystem.remove(stagedURL) }.value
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
        let downloads = library.downloads
        let filesystem = filesystem
        let reconciliation = Task.detached(priority: .utility) {
            filesystem.reconcile(downloads: downloads)
        }
        session.getAllTasks { [weak self] restoredTasks in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.restoreTaskStates(restoredTasks)
                self.apply(await reconciliation.value)
            }
        }
    }

    func completeBackgroundEvents(_ completion: @escaping () -> Void) {
        backgroundEventsCompletions.append(completion)
        completeBackgroundEventsIfReady()
    }

    /// The ad map saved with the episode's download; nil without a download, or for one made without a map.
    func megaphoneMap(for episodeID: EpisodeID) -> MegaphoneAdMap? {
        localURL(for: episodeID).flatMap(DownloadFilesystem.adMap(forFileAt:))
    }

    func localURL(for episodeID: EpisodeID) -> URL? {
        guard let metadata = library.downloads[episodeID],
              let url = filesystem.fileURL(for: metadata.relativePath),
              filesystem.isRegularFile(at: url)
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

            guard tasks[episodeID] == nil else {
                if tasks[episodeID] !== task { task.cancel() }
                continue
            }
            guard task.state == .running || task.state == .suspended else { continue }
            generations[episodeID, default: 0] &+= 1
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

    /// URLSession reports progress for every chunk written, many times a second, and each publish redraws every
    /// view observing downloads. Only a step a progress readout can show goes out: 1%, or 1 MB of a download whose
    /// size is unknown, whose readout counts bytes.
    func receiveProgress(episodeID: EpisodeID, task: URLSessionTask, bytesWritten: Int64, bytesExpected: Int64) {
        guard isCurrent(task, for: episodeID), episodeOperations[episodeID] == nil else { return }
        guard library.episode(id: episodeID) != nil else {
            publish(episodeID, state: .failed(.invalidTaskIdentity))
            return
        }
        let fraction = progress(bytesWritten, expected: bytesExpected)
        if let shown = items[episodeID], case .downloading(let shownFraction) = shown.state,
           shown.bytesExpected == bytesExpected, shown.bytesWritten > 0,
           bytesExpected > 0 ? abs(fraction - shownFraction) < 0.01 : bytesWritten - shown.bytesWritten < 1_000_000 {
            return
        }
        publish(
            episodeID,
            state: .downloading(progress: fraction),
            bytesWritten: bytesWritten,
            bytesExpected: bytesExpected
        )
    }

    /// `mimeType` is the type the server sent with the file, used to name it when the enclosure URL doesn't.
    func receiveFinished(
        episodeID: EpisodeID, task: URLSessionTask, stagedURL: URL, bytesExpected: Int64, mimeType: String? = nil
    ) async {
        await serialize(episodeID) {
            await self.finishFileAndMetadata(
                episodeID: episodeID, task: task, stagedURL: stagedURL, bytesExpected: bytesExpected,
                mimeType: mimeType
            )
        }
    }

#if DEBUG
    private func finishFixture(episodeID: EpisodeID, stagedURL: URL, bytesExpected: Int64) async {
        await serialize(episodeID) {
            await self.finishFileAndMetadata(episodeID: episodeID, task: nil, stagedURL: stagedURL,
                                             bytesExpected: bytesExpected, mimeType: nil)
        }
    }
#endif

    private func finishFileAndMetadata(
        episodeID: EpisodeID,
        task: URLSessionTask?,
        stagedURL: URL,
        bytesExpected: Int64,
        mimeType: String?
    ) async {
        if let task, !isCurrent(task, for: episodeID) {
            await Task.detached { [filesystem] in filesystem.discard(stagedURL) }.value
            refreshUnreferencedFiles()
            return
        }
        if task != nil { tasks.removeValue(forKey: episodeID) }
        let generation = generations[episodeID, default: 0]
        guard library.episode(id: episodeID) != nil else {
            publish(episodeID, state: .failed(.invalidTaskIdentity))
            refreshUnreferencedFiles()
            return
        }
        guard filesystem.isRegularFile(at: stagedURL) else {
            publish(episodeID, state: .failed(.missingFile))
            refreshUnreferencedFiles()
            return
        }

        let previousMetadata = library.downloads[episodeID]
        let committed: (relativePath: String, url: URL, byteCount: Int64)
        let ext = Self.fileExtension(enclosureURL: library.episode(id: episodeID)?.enclosureURL, mimeType: mimeType)
        let adMap = Self.megaphoneMap(from: task?.taskDescription)
        do {
            committed = try await Task.detached { [filesystem] in
                let saved = try filesystem.commit(stagedURL, fileExtension: ext)
                if let adMap {
                    // The map describes the session's file; a file of another size isn't that session.
                    if adMap.contentLength == saved.byteCount {
                        do {
                            try filesystem.writeAdMap(adMap, forFileAt: saved.url)
                        } catch {
                            Logger.downloads.error("ad map not saved: \(error.localizedDescription, privacy: .public)")
                        }
                    } else {
                        Logger.downloads.notice("ad map dropped: the file is not the session it describes")
                    }
                }
                return saved
            }.value
        } catch {
            if generations[episodeID] == generation {
                publish(episodeID, state: .failed(failure(for: error)))
            }
            refreshUnreferencedFiles()
            return
        }
        let (relativePath, finalURL, byteCount) = committed
        if generations[episodeID] != generation {
            await Task.detached { [filesystem] in filesystem.discard(finalURL) }.value
            refreshUnreferencedFiles()
            return
        }
        do {
            try await library.recordDownload(episodeID: episodeID, relativePath: relativePath, byteCount: byteCount)
        } catch {
            await Task.detached { [filesystem] in filesystem.discard(finalURL) }.value
            if generations[episodeID] != generation { return }
            if let previousMetadata,
               let previousURL = filesystem.fileURL(for: previousMetadata.relativePath),
               filesystem.isRegularFile(at: previousURL) {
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
        if generations[episodeID] != generation {
            do {
                if let previousMetadata {
                    try await library.recordDownload(episodeID: episodeID,
                                                     relativePath: previousMetadata.relativePath,
                                                     byteCount: previousMetadata.byteCount)
                } else {
                    try await library.removeDownload(episodeID: episodeID)
                }
                await Task.detached { [filesystem] in filesystem.discard(finalURL) }.value
            } catch {
                publish(episodeID, state: .failed(.persistence))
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

    func receiveFailure(episodeID: EpisodeID, task: URLSessionTask, failure: DownloadFailure) {
        guard isCurrent(task, for: episodeID), episodeOperations[episodeID] == nil else { return }
        tasks.removeValue(forKey: episodeID)
        publish(episodeID, state: .failed(failure))
        refreshStorageSummary()
        refreshUnreferencedFiles()
    }

    func receiveCompletion(episodeID: EpisodeID, task: URLSessionTask, errorDescription: String?, cancelled: Bool) {
        guard isCurrent(task, for: episodeID), episodeOperations[episodeID] == nil else { return }
        guard let errorDescription else { return }
        tasks.removeValue(forKey: episodeID)
        publish(episodeID, state: cancelled ? .cancelled : .failed(.transport(message: errorDescription)))
    }

    private func isCurrent(_ task: URLSessionTask, for episodeID: EpisodeID) -> Bool {
        tasks[episodeID] === task
    }

#if DEBUG
    /// Cancels every transfer and releases the session and its delegate, which a URLSession otherwise keeps alive.
    func invalidateSession() {
        session.invalidateAndCancel()
    }

    func applyFixture(_ fixture: DownloadFixtureState, to episode: StoredEpisode) async throws {
        switch fixture {
        case let .downloading(bytesWritten, bytesExpected):
            publish(episode.id, state: .downloading(progress: progress(bytesWritten, expected: bytesExpected)),
                    bytesWritten: bytesWritten, bytesExpected: bytesExpected)
        case let .failed(failure):
            publish(episode.id, state: .failed(failure))
        case .cancelled:
            publish(episode.id, state: .cancelled)
        case let .downloaded(data):
            generations[episode.id, default: 0] &+= 1
            let stagedURL = filesystem.stagingDirectory
                .appendingPathComponent(UUID().uuidString.lowercased())
                .appendingPathExtension("part")
            try data.write(to: stagedURL, options: .atomic)
            await finishFixture(episodeID: episode.id, stagedURL: stagedURL, bytesExpected: Int64(data.count))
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
        guard backgroundEventsFinished, !backgroundEventsCompletions.isEmpty else {
            return
        }
        let completions = backgroundEventsCompletions
        backgroundEventsFinished = false
        backgroundEventsCompletions = []
        for completion in completions {
            completion()
        }
    }

    private func reconcileStoredDownloads() {
        apply(filesystem.reconcile(downloads: library.downloads))
    }

    private func apply(_ reconciliation: DownloadReconciliation) {
        let validEpisodeIDs = Set(library.downloads.keys)
        let restoredItems = reconciliation.items.filter { episodeID, _ in
            validEpisodeIDs.contains(episodeID)
        }
        items = restoredItems.merging(items) { _, current in current }
        storageSummary = reconciliation.storageSummary
        unreferencedFiles = reconciliation.unreferencedFiles
    }


    private func publish(
        _ episodeID: EpisodeID,
        state: DownloadItemState,
        bytesWritten: Int64? = nil,
        bytesExpected: Int64? = nil,
        localURL: URL? = nil
    ) {
        let previous = items[episodeID]
        if case .downloading = state, case .downloading = previous?.state {
            // Progress ticks; only state changes are logged.
        } else if previous?.state != state {
            // File paths and transport messages stay out of the public part.
            let summary = switch state {
            case .downloaded: "downloaded"
            case .failed(.transport): "failed(transport)"
            default: String(describing: state)
            }
            Logger.downloads.notice("\(episodeID.guid, privacy: .private): \(summary, privacy: .public)")
        }
        items[episodeID] = DownloadSnapshot(
            episodeID: episodeID,
            state: state,
            bytesWritten: bytesWritten ?? previous?.bytesWritten ?? 0,
            bytesExpected: bytesExpected ?? previous?.bytesExpected ?? -1,
            localURL: localURL
        )
    }

    private func refreshStorageSummary() {
        storageSummary = StorageSummary(
            downloadedBytes: filesystem.downloadedBytes(library.downloads),
            freeBytes: freeBytesProvider()
        )
    }

    private func refreshUnreferencedFiles() {
        unreferencedFiles = filesystem.unreferencedFiles(library.downloads)
    }

    /// AVPlayer opens a local file by its extension (a stream gets its type from the server instead), and fails one
    /// it can't place with "Cannot Open". The enclosure's extension is used when it names an audio or video type;
    /// otherwise the type the server sent, as for feeds whose URLs have none (`cdn.pod-rss.top` serves `audio/mpeg`
    /// from `…/87-bromance-full`, which was saved as `.audio` and never played).
    nonisolated static func fileExtension(enclosureURL: URL?, mimeType: String?) -> String {
        let ext = enclosureURL?.pathExtension ?? ""
        if UTType(filenameExtension: ext)?.conforms(to: .audiovisualContent) == true { return ext }
        if let mimeType, let type = UTType(mimeType: mimeType), type.conforms(to: .audiovisualContent),
           let typeExtension = type.preferredFilenameExtension {
            return typeExtension
        }
        return ext.isEmpty ? "audio" : ext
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

    /// `map` is the ad map of the Megaphone session the transfer downloads, carried after a `|`.
    nonisolated static func taskDescription(for episodeID: EpisodeID, map: MegaphoneAdMap? = nil) -> String {
        let data = try? JSONEncoder().encode(episodeID)
        var description = "\(taskDescriptionPrefix)\(data?.base64EncodedString() ?? "")"
        if let map, let mapData = try? JSONEncoder().encode(map) {
            description += "|\(mapData.base64EncodedString())"
        }
        return description
    }

    private nonisolated static let taskDescriptionPrefix = "feedhouse.download."

    nonisolated static func episodeID(from taskDescription: String?) -> EpisodeID? {
        guard let taskDescription,
              taskDescription.hasPrefix(taskDescriptionPrefix),
              let payload = taskDescription.dropFirst(taskDescriptionPrefix.count)
                .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first,
              let data = Data(base64Encoded: String(payload))
        else {
            return nil
        }
        return try? JSONDecoder().decode(EpisodeID.self, from: data)
    }

    nonisolated static func megaphoneMap(from taskDescription: String?) -> MegaphoneAdMap? {
        guard let taskDescription, taskDescription.hasPrefix(taskDescriptionPrefix),
              let separator = taskDescription.firstIndex(of: "|"),
              let data = Data(base64Encoded: String(taskDescription[taskDescription.index(after: separator)...]))
        else {
            return nil
        }
        return try? JSONDecoder().decode(MegaphoneAdMap.self, from: data)
    }

}

// URLSession invokes this delegate serially. Staged-file persistence drains on MainActor
// before the background-events completion is delivered.
final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let filesystem: DownloadFilesystem
    private let serviceLock = NSLock()
    private weak var service: DownloadService?
    private var pendingFinishedDownloads = 0
    private var backgroundEventsFinished = false

    init(filesystem: DownloadFilesystem) {
        self.filesystem = filesystem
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
                task: downloadTask,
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
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(response.statusCode) {
            let statusCode = response.statusCode
            dispatchFinished { $0.receiveFailure(episodeID: episodeID, task: downloadTask,
                                                 failure: .httpStatus(code: statusCode)) }
            return
        }
        let stagedURL: URL
        do {
            stagedURL = try filesystem.stage(location)
        } catch {
            let error = error as NSError
            let isStorageFull = error.domain == NSCocoaErrorDomain &&
                error.code == NSFileWriteOutOfSpaceError
            let failure: DownloadFailure = isStorageFull ? .storageFull : .persistence
            dispatchFinished { $0.receiveFailure(episodeID: episodeID, task: downloadTask, failure: failure) }
            return
        }

        let bytesExpected = downloadTask.countOfBytesExpectedToReceive
        let mimeType = downloadTask.response?.mimeType
        dispatchFinished {
            await $0.receiveFinished(
                episodeID: episodeID,
                task: downloadTask,
                stagedURL: stagedURL,
                bytesExpected: bytesExpected,
                mimeType: mimeType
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
                task: task,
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
