import AVFoundation
import CryptoKit
import Foundation
import OSLog
import UniformTypeIdentifiers
// swiftlint:disable file_length

/// What playback wants cached: the playing episode in full, then the next ones in Up Next.
struct MediaCachePlan: Equatable, Sendable {
    var current: URL?
    var upcoming: [URL] = []
    var isPlaying = false
}

struct MediaCacheStatus: Equatable, Sendable {
    let cachedBytes: Int64
    let contentLength: Int64?

    var isComplete: Bool { contentLength.map { $0 > 0 && cachedBytes >= $0 } ?? false }
}

enum MediaCacheError: Error {
    case httpStatus(Int)
    case unknownLength
    case emptyResponse
    case unreadable
}

/// Streamed episode audio kept in Caches, separate from downloads: evicted oldest first past its limit, and iOS may
/// purge it. Each episode is one sparse file plus a JSON record of the byte ranges it holds.
///
/// AVPlayer reads cached episodes through `AVAssetResourceLoader`, so bytes on disk play at once and missing ones are
/// fetched with HTTP range requests, starting where the player is reading. Once the listener plays, the rest of the
/// episode is fetched too, so a later seek reads from disk; after that the first `headBytes` of each upcoming episode,
/// then the upcoming episodes in full.
///
/// One HTTP fetch runs at a time. Every piece of mutable state lives on `queue`, which is also the URLSession delegate
/// queue and the resource loader's delegate queue.
final class MediaCacheStore: NSObject, @unchecked Sendable {
    static let schemePrefix = "feedhouse-cache-"

    let queue = DispatchQueue(label: "\(AppIdentifier.base).media-cache", qos: .userInitiated)
    private let directory: URL
    private let configuration: URLSessionConfiguration
    private let headBytes: Int64
    private let freeBytes: @Sendable () -> Int64
    private lazy var session: URLSession = {
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        return URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }()

    private var entries: [String: Entry] = [:]
    private var limit: Int64
    private var plan = MediaCachePlan()
    /// Planned fetches start once the listener plays and keep going through a pause, until another episode is chosen
    /// without playing it.
    private var planActive = false
    /// Upcoming episodes Clear Cache left out, until another episode becomes current.
    private var heldPreloads: Set<String> = []
    private var freeBytesSample: (bytes: Int64, at: Date)?
    private var fetch: Fetch?
    private var loaded = false
    private var onSummary: (@Sendable (Int64) -> Void)?
    private var publishedBytes: Int64?
    private var bytesSinceSummary: Int64 = 0

    private static let logger = Logger(subsystem: AppIdentifier.base, category: "mediaCache")
    private static let respondChunk: Int64 = 512 * 1024
    /// Bytes handed to one loading request before others get a turn, so a cancellation lands between passes.
    private static let bytesPerPass: Int64 = 4 * 1024 * 1024
    /// A fetch about to reach the bytes the player asks for keeps running instead of restarting there.
    private static let refocusTolerance: Int64 = 1024 * 1024
    private static let saveInterval: Int64 = 4 * 1024 * 1024
    /// What the player may read ahead of a request for an episode the listener hasn't played yet, a few minutes of
    /// typical podcast audio.
    private static let pausedReadAhead: Int64 = 4 * 1024 * 1024
    /// Planned fetches leave this much of the device's opportunistic free space alone.
    private static let freeSpaceMargin: Int64 = 512 * 1024 * 1024

    init(
        directory: URL,
        limit: Int64,
        sessionConfiguration: URLSessionConfiguration? = nil,
        headBytes: Int64 = 2 * 1024 * 1024,
        freeBytes: (@Sendable () -> Int64)? = nil
    ) {
        self.directory = directory
        self.limit = limit
        self.headBytes = headBytes
        self.freeBytes = freeBytes ?? { [directory] in
            (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForOpportunisticUsageKey]))?
                .volumeAvailableCapacityForOpportunisticUsage.map { Int64($0) } ?? 0
        }
        let configuration = sessionConfiguration ?? URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        self.configuration = configuration
        super.init()
        queue.async { self.load() }
    }

    // MARK: Interface (any thread)

    func setSummaryHandler(_ handler: @escaping @Sendable (Int64) -> Void) {
        queue.async {
            self.onSummary = handler
            self.publishedBytes = nil
            self.publishSummary()
        }
    }

    /// An asset that plays `url` through the cache; a non-HTTP URL plays directly.
    func asset(for url: URL) -> AVURLAsset {
        guard let cacheURL = Self.cacheURL(for: url) else { return AVURLAsset(url: url) }
        let asset = AVURLAsset(url: cacheURL)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    func update(_ plan: MediaCachePlan) {
        queue.async { self.apply(plan) }
    }

    func setLimit(_ bytes: Int64) {
        queue.async {
            self.limit = bytes
            self.evictIfNeeded()
            self.publishSummary()
            self.schedule()
        }
    }

    /// Removes everything except the playing episode, and holds off planned fetches until playback starts again.
    func clear() {
        queue.async {
            var kept = Set(self.entries.values.filter { !$0.requests.isEmpty }.map(\.key))
            if let current = self.plan.current { kept.insert(Self.key(for: current)) }
            for entry in self.entries.values where !kept.contains(entry.key) {
                self.remove(entry)
            }
            // The playing episode keeps filling; the next ones wait until another episode plays.
            self.heldPreloads = Set(self.plan.upcoming.map(Self.key(for:)))
            self.publishSummary()
            self.schedule()
        }
    }

    func status(for url: URL) async -> MediaCacheStatus? {
        await withCheckedContinuation { continuation in
            queue.async {
                let entry = self.entries[Self.key(for: url)]
                continuation.resume(returning: entry.map {
                    MediaCacheStatus(cachedBytes: $0.record.ranges.byteCount, contentLength: $0.record.contentLength)
                })
            }
        }
    }

    /// Cancels the fetch and releases the session, which otherwise keeps this store alive.
    func invalidate() {
        queue.async {
            self.fetch = nil
            self.session.invalidateAndCancel()
        }
    }

    static func cacheURL(for url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return URL(string: schemePrefix + url.absoluteString)
    }

    static func sourceURL(from url: URL) -> URL? {
        let string = url.absoluteString
        guard string.hasPrefix(schemePrefix) else { return nil }
        return URL(string: String(string.dropFirst(schemePrefix.count)))
    }

    // MARK: Plan

    private func apply(_ newPlan: MediaCachePlan) {
        let previous = plan
        plan = newPlan
        if newPlan.current != previous.current { heldPreloads = [] }
        if newPlan.isPlaying {
            planActive = true
        } else if newPlan.current != previous.current {
            planActive = false
        }
        let now = Date()
        for url in [newPlan.current].compactMap({ $0 }) + newPlan.upcoming {
            entry(for: url).lastAccess = now
        }
        let planned = plannedKeys()
        for entry in entries.values where entry.requests.isEmpty && !planned.contains(entry.key)
            && fetch?.job.key != entry.key {
            entry.closeHandle()
        }
        schedule()
    }

    private func plannedKeys() -> Set<String> {
        Set(([plan.current].compactMap { $0 } + plan.upcoming).map(Self.key(for:)))
    }

    // MARK: Scheduling

    private func schedule() {
        guard loaded else { return }
        let job = nextJob()
        if let fetch {
            if let job, covers(fetch, job) { return }
            fetch.task.cancel()
            self.fetch = nil
            if let entry = entries[fetch.job.key] { save(entry) }
        }
        guard let job, let entry = entries[job.key] else { return }
        var request = URLRequest(url: entry.record.sourceURL)
        let end = job.end.map { String($0 - 1) } ?? ""
        request.setValue("bytes=\(job.start)-\(end)", forHTTPHeaderField: "Range")
        // Fetches nobody is waiting on respect Low Data Mode.
        request.allowsConstrainedNetworkAccess = !job.background
        let task = session.dataTask(with: request)
        task.priority = job.background ? URLSessionTask.lowPriority : URLSessionTask.highPriority
        fetch = Fetch(job: job, task: task, writeOffset: job.start)
        Self.logger.info(
            "fetch \(job.key.prefix(8), privacy: .public) bytes \(job.start)-\(end, privacy: .public)\(job.background ? " (planned)" : "", privacy: .public)"
        )
        task.resume()
    }

    private func covers(_ fetch: Fetch, _ job: Job) -> Bool {
        guard fetch.job.key == job.key, let entry = entries[job.key] else { return false }
        if entry.ignoresRanges { return true }
        if let end = fetch.job.end, job.start >= end { return false }
        return job.start >= fetch.writeOffset && job.start <= fetch.writeOffset + Self.refocusTolerance
    }

    private func nextJob() -> Job? {
        let now = Date()
        // Bytes the player is waiting for come first, the most recently read episode first. AVPlayer keeps a
        // read-to-end request open even while paused, so until the listener plays an episode it gets only a short
        // read-ahead past where each request started, as it would streaming directly.
        let playing = planActive ? plan.current.map(Self.key(for:)) : nil
        for entry in entries.values.sorted(by: { $0.lastAccess > $1.lastAccess }) where !entry.requests.isEmpty {
            let readAhead = entry.key == playing ? nil : Self.pausedReadAhead
            guard !entry.uncacheable, entry.retryAfter.map({ $0 <= now }) ?? true,
                  let start = entry.neededOffset(readAhead: readAhead)
            else { continue }
            if let job = job(for: entry, from: start, background: false, maxLength: readAhead) { return job }
        }
        guard planActive else { return nil }
        var budget = limit
        if let url = plan.current {
            let entry = entry(for: url)
            budget -= entry.record.contentLength ?? 0
            if canFill(entry, now: now), let job = job(for: entry, from: entry.focus, background: true) { return job }
        }
        let upcoming = plan.upcoming.map { entry(for: $0) }.filter { !heldPreloads.contains($0.key) }
        for entry in upcoming where canFill(entry, now: now) {
            let headEnd = min(headBytes, entry.record.contentLength ?? headBytes)
            if let gap = entry.record.ranges.firstGap(in: 0..<headEnd, from: 0) {
                return Job(key: entry.key, start: gap.lowerBound, end: gap.upperBound, background: true)
            }
        }
        for entry in upcoming {
            if let length = entry.record.contentLength {
                budget -= length
                // An episode that would push the cache past its limit isn't fetched ahead of time.
                guard budget >= 0 else { return nil }
            }
            if canFill(entry, now: now), let job = job(for: entry, from: 0, background: true) { return job }
        }
        return nil
    }

    private func canFill(_ entry: Entry, now: Date) -> Bool {
        guard !entry.uncacheable, entry.retryAfter.map({ $0 <= now }) ?? true else { return false }
        let missing = entry.record.contentLength.map { $0 - entry.record.ranges.byteCount } ?? headBytes
        return missing > 0 && availableBytes(now: now) - missing > Self.freeSpaceMargin
    }

    /// Free space, sampled at most every few seconds: asking the volume blocks the queue AVPlayer reads through.
    private func availableBytes(now: Date) -> Int64 {
        if let sample = freeBytesSample, now.timeIntervalSince(sample.at) < 10 { return sample.bytes }
        let bytes = freeBytes()
        freeBytesSample = (bytes, now)
        return bytes
    }

    private func job(for entry: Entry, from offset: Int64, background: Bool, maxLength: Int64? = nil) -> Job? {
        guard let length = entry.record.contentLength else {
            return Job(key: entry.key, start: offset, end: maxLength.map { offset + $0 }, background: background)
        }
        let bounds: Range<Int64> = 0..<length
        guard let gap = entry.record.ranges.firstGap(in: bounds, from: offset)
            ?? entry.record.ranges.firstGap(in: bounds, from: 0)
        else {
            return nil
        }
        let end = maxLength.map { min(gap.upperBound, gap.lowerBound + $0) } ?? gap.upperBound
        return Job(key: entry.key, start: gap.lowerBound, end: end, background: background)
    }

    // MARK: Serving the player

    private func serve(_ entry: Entry) {
        guard !entry.requests.isEmpty else { return }
        var needsAnotherPass = false
        entry.requests.removeAll { request in
            if request.isCancelled || request.isFinished { return true }
            guard let length = entry.record.contentLength, let type = entry.record.contentType else { return false }
            if let information = request.contentInformationRequest {
                information.contentType = type
                information.contentLength = length
                information.isByteRangeAccessSupported = true
            }
            guard let dataRequest = request.dataRequest else {
                request.finishLoading()
                return true
            }
            let end = dataRequest.requestsAllDataToEndOfResource
                ? length
                : min(length, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))
            var offset = dataRequest.currentOffset
            var sent: Int64 = 0
            while offset < end, sent < Self.bytesPerPass {
                let count = min(
                    entry.record.ranges.contiguousLength(from: offset), end - offset,
                    Self.respondChunk, Self.bytesPerPass - sent
                )
                guard count > 0 else { break }
                guard let bytes = read(entry, offset: offset, count: count) else {
                    request.finishLoading(with: MediaCacheError.unreadable)
                    return true
                }
                dataRequest.respond(with: bytes)
                offset += count
                sent += count
            }
            if offset >= end {
                request.finishLoading()
                return true
            }
            if entry.record.ranges.contiguousLength(from: offset) > 0 { needsAnotherPass = true }
            return false
        }
        guard needsAnotherPass else { return }
        queue.async { [weak self, weak entry] in
            guard let self, let entry, self.entries[entry.key] === entry else { return }
            self.serve(entry)
        }
    }

    // MARK: Fetch callbacks

    private func receive(_ response: URLResponse, for task: URLSessionDataTask) -> URLSession.ResponseDisposition {
        guard var fetch, fetch.task === task, let entry = entries[fetch.job.key] else { return .cancel }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            self.fetch = nil
            fail(entry, MediaCacheError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0))
            schedule()
            return .cancel
        }
        var start: Int64 = 0
        var total: Int64?
        if http.statusCode == 206,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let parsed = Self.parseContentRange(contentRange) {
            start = parsed.start
            total = parsed.total
        } else {
            // A full body starts at byte zero. One answering a range further in means the server can't do ranges.
            if fetch.job.start > 0 { entry.ignoresRanges = true }
            total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        }
        guard let total else {
            // AVPlayer needs a length up front; the engine plays such a file directly instead.
            Self.logger.notice("\(entry.key.prefix(8), privacy: .public) has no length, not caching")
            entry.uncacheable = true
            failRequests(of: entry, MediaCacheError.unknownLength)
            self.fetch = nil
            schedule()
            return .cancel
        }
        if let known = entry.record.contentLength, known != total {
            // The episode file changed on the server; what's on disk belongs to the old one.
            Self.logger.notice("\(entry.key.prefix(8), privacy: .public) changed length, discarding")
            entry.reset(data: dataURL(entry.key), record: recordURL(entry.key))
        }
        entry.record.contentLength = total
        entry.record.contentType = Self.contentType(mimeType: http.mimeType, url: entry.record.sourceURL)
        fetch.writeOffset = start
        self.fetch = fetch
        serve(entry)
        return .allow
    }

    private func receive(_ data: Data, for task: URLSessionDataTask) {
        guard var fetch, fetch.task === task, let entry = entries[fetch.job.key] else { return }
        let range = fetch.writeOffset..<fetch.writeOffset + Int64(data.count)
        do {
            try write(data, at: range.lowerBound, to: entry)
        } catch {
            task.cancel()
            self.fetch = nil
            fail(entry, error)
            schedule()
            return
        }
        entry.record.ranges.insert(range)
        entry.failures = 0
        fetch.writeOffset = range.upperBound
        fetch.receivedBytes += Int64(data.count)
        self.fetch = fetch
        entry.unsavedBytes += Int64(data.count)
        if entry.unsavedBytes >= Self.saveInterval { save(entry) }
        bytesSinceSummary += Int64(data.count)
        if bytesSinceSummary >= Self.saveInterval {
            evictIfNeeded()
            publishSummary()
        }
        serve(entry)
        // A fetch that has what it came for stops: a bounded one from a server ignoring ranges, or one of unknown
        // extent running into bytes already held. The next fetch starts after them.
        let reachedEnd = fetch.job.end.map { fetch.writeOffset >= $0 } ?? false
        let ranIntoHeldBytes = fetch.job.end == nil && !entry.ignoresRanges
            && entry.record.contentLength.map { fetch.writeOffset < $0 } == true
            && entry.record.ranges.contiguousLength(from: fetch.writeOffset) > 0
        if reachedEnd || ranIntoHeldBytes {
            task.cancel()
            self.fetch = nil
            save(entry)
            evictIfNeeded()
            publishSummary()
            schedule()
        }
    }

    private func complete(_ task: URLSessionTask, error: Error?) {
        guard let fetch, fetch.task === task else { return }
        self.fetch = nil
        if let entry = entries[fetch.job.key] {
            if let error {
                fail(entry, error)
            } else if fetch.receivedBytes == 0 {
                // Retrying a server that answers with nothing would loop.
                fail(entry, MediaCacheError.emptyResponse)
            }
            save(entry)
        }
        evictIfNeeded()
        publishSummary()
        schedule()
    }

    private func fail(_ entry: Entry, _ error: Error) {
        entry.failures += 1
        Self.logger.notice(
            "\(entry.key.prefix(8), privacy: .public) fetch failed (\(entry.failures)): \(error.localizedDescription, privacy: .private)"
        )
        // A dropped connection or a struggling server is retried while the player waits, as AVPlayer would on its
        // own: it plays what it has and stalls. Anything else fails the player's requests so the engine can stream
        // directly. Retries back off, the player's up to 15 s, planned fetches up to half an hour.
        let transient = switch error {
        case is URLError: true
        case let MediaCacheError.httpStatus(code): code >= 500
        default: false
        }
        if !transient { failRequests(of: entry, error) }
        let waiting = !entry.requests.isEmpty
        let backoff = (waiting ? 1.0 : 30.0) * pow(2, Double(min(entry.failures - 1, 10)))
        let delay = min(backoff, waiting ? 15 : 1_800)
        entry.retryAfter = Date().addingTimeInterval(delay)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.schedule() }
    }

    private func failRequests(of entry: Entry, _ error: Error) {
        let requests = entry.requests
        entry.requests = []
        for request in requests where !request.isCancelled && !request.isFinished {
            request.finishLoading(with: error)
        }
    }

    // MARK: Storage

    private func entry(for url: URL) -> Entry {
        let key = Self.key(for: url)
        if let entry = entries[key] { return entry }
        let entry = Entry(key: key, record: EntryRecord(sourceURL: url, ranges: ByteRanges(), lastAccess: Date()))
        entries[key] = entry
        return entry
    }

    private func load() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        for url in files where url.pathExtension == "json" {
            let key = url.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: url), var record = try? decoder.decode(EntryRecord.self, from: data)
            else {
                try? fileManager.removeItem(at: url)
                continue
            }
            // iOS may have purged or cut short the audio; trust only what the file still holds.
            let size = (try? fileManager.attributesOfItem(atPath: dataURL(key).path)[.size] as? NSNumber)?.int64Value
            record.ranges.truncate(to: size ?? 0)
            entries[key] = Entry(key: key, record: record)
        }
        for url in files where url.pathExtension == "media"
            && entries[url.deletingPathExtension().lastPathComponent] == nil {
            try? fileManager.removeItem(at: url)
        }
        loaded = true
        evictIfNeeded()
        publishSummary()
        schedule()
    }

    private func evictIfNeeded() {
        var total = entries.values.reduce(into: Int64(0)) { $0 += $1.record.ranges.byteCount }
        guard total > limit else { return }
        let protected = plannedKeys()
            .union(entries.values.filter { !$0.requests.isEmpty }.map(\.key))
            .union(fetch.map { [$0.job.key] } ?? [])
        let candidates = entries.values
            .filter { !protected.contains($0.key) }
            .sorted { $0.lastAccess < $1.lastAccess }
        for entry in candidates {
            guard total > limit else { break }
            total -= entry.record.ranges.byteCount
            remove(entry)
        }
    }

    private func remove(_ entry: Entry) {
        if fetch?.job.key == entry.key {
            fetch?.task.cancel()
            fetch = nil
        }
        failRequests(of: entry, CocoaError(.fileNoSuchFile))
        entry.closeHandle()
        try? FileManager.default.removeItem(at: dataURL(entry.key))
        try? FileManager.default.removeItem(at: recordURL(entry.key))
        entries[entry.key] = nil
    }

    private func save(_ entry: Entry) {
        guard entries[entry.key] === entry, entry.record.ranges.byteCount > 0 else { return }
        entry.unsavedBytes = 0
        var record = entry.record
        record.lastAccess = entry.lastAccess
        guard let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: recordURL(entry.key), options: .atomic)
    }

    private func publishSummary() {
        bytesSinceSummary = 0
        let total = entries.values.reduce(into: Int64(0)) { $0 += $1.record.ranges.byteCount }
        guard total != publishedBytes, let onSummary else { return }
        publishedBytes = total
        onSummary(total)
    }

    private func handle(for entry: Entry) throws -> FileHandle {
        if let handle = entry.handle { return handle }
        let url = dataURL(entry.key)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: url)
        entry.handle = handle
        return handle
    }

    private func write(_ data: Data, at offset: Int64, to entry: Entry) throws {
        let handle = try handle(for: entry)
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    private func read(_ entry: Entry, offset: Int64, count: Int64) -> Data? {
        guard let handle = try? handle(for: entry) else { return nil }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: Int(count)),
              data.count == Int(count)
        else {
            return nil
        }
        return data
    }

    private func dataURL(_ key: String) -> URL { directory.appendingPathComponent("\(key).media") }
    private func recordURL(_ key: String) -> URL { directory.appendingPathComponent("\(key).json") }

    static func key(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func parseContentRange(_ value: String) -> (start: Int64, total: Int64?)? {
        // "bytes 200-1023/146515", or "bytes 200-1023/*" when the server doesn't know the length.
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bytes" else { return nil }
        let rangeAndTotal = parts[1].split(separator: "/", maxSplits: 1)
        guard rangeAndTotal.count == 2,
              let start = rangeAndTotal[0].split(separator: "-").first.flatMap({ Int64($0) })
        else {
            return nil
        }
        return (start, Int64(rangeAndTotal[1]))
    }

    static func contentType(mimeType: String?, url: URL) -> String {
        if let mimeType, let type = UTType(mimeType: mimeType), type.conforms(to: .audiovisualContent) {
            return type.identifier
        }
        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .audiovisualContent) {
            return type.identifier
        }
        return UTType.mp3.identifier
    }
}

// MARK: - Delegates

extension MediaCacheStore: AVAssetResourceLoaderDelegate {
    func resourceLoader(
        _: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard let url = loadingRequest.request.url, let source = Self.sourceURL(from: url) else { return false }
        let entry = entry(for: source)
        // Without a length the player can't read through the cache; failing makes the engine stream directly.
        guard !entry.uncacheable else { return false }
        entry.lastAccess = Date()
        if let dataRequest = loadingRequest.dataRequest { entry.focus = dataRequest.requestedOffset }
        entry.requests.append(loadingRequest)
        serve(entry)
        schedule()
        return true
    }

    func resourceLoader(_: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        for entry in entries.values {
            entry.requests.removeAll { $0 === loadingRequest }
        }
        schedule()
    }
}

extension MediaCacheStore: URLSessionDataDelegate {
    func urlSession(
        _: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(receive(response, for: dataTask))
    }

    func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        receive(data, for: dataTask)
    }

    func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        complete(task, error: error)
    }
}

// MARK: - Model

private struct EntryRecord: Codable {
    var sourceURL: URL
    var contentLength: Int64?
    var contentType: String?
    var ranges: ByteRanges
    var lastAccess: Date
}

private struct Job {
    let key: String
    let start: Int64
    /// Exclusive; nil until the length is known.
    let end: Int64?
    /// Nobody is waiting for these bytes yet.
    let background: Bool
}

private struct Fetch {
    let job: Job
    let task: URLSessionDataTask
    var writeOffset: Int64
    var receivedBytes: Int64 = 0
}

private final class Entry {
    let key: String
    var record: EntryRecord
    var lastAccess: Date
    var handle: FileHandle?
    var requests: [AVAssetResourceLoadingRequest] = []
    /// Where the player last asked to read; the rest of the episode is fetched from here on.
    var focus: Int64 = 0
    var unsavedBytes: Int64 = 0
    var failures = 0
    var retryAfter: Date?
    var ignoresRanges = false
    /// The server gives no length, so this run plays it directly.
    var uncacheable = false

    init(key: String, record: EntryRecord) {
        self.key = key
        self.record = record
        lastAccess = record.lastAccess
    }

    /// The first byte a waiting loading request still needs, or where to start learning the length. With a
    /// `readAhead`, a request no longer needs bytes that far past where it started.
    func neededOffset(readAhead: Int64?) -> Int64? {
        var needed: Int64?
        for request in requests where !request.isCancelled && !request.isFinished {
            let start = request.dataRequest?.currentOffset ?? 0
            guard let length = record.contentLength else {
                needed = min(needed ?? start, start)
                continue
            }
            guard let dataRequest = request.dataRequest else { continue }
            var end = dataRequest.requestsAllDataToEndOfResource
                ? length
                : min(length, dataRequest.requestedOffset + Int64(dataRequest.requestedLength))
            if let readAhead { end = min(end, dataRequest.requestedOffset + readAhead) }
            let next = start + record.ranges.contiguousLength(from: start)
            if next < end { needed = min(needed ?? next, next) }
        }
        return needed
    }

    func closeHandle() {
        try? handle?.close()
        handle = nil
    }

    func reset(data dataURL: URL, record recordURL: URL) {
        closeHandle()
        try? FileManager.default.removeItem(at: dataURL)
        try? FileManager.default.removeItem(at: recordURL)
        record.ranges = ByteRanges()
        record.contentLength = nil
    }
}
// swiftlint:enable file_length
