import CryptoKit
import Foundation
import FeedHouseCore

/// Finds the listening segments (promotions, intros, outros) the FeedHouse proxy published for an episode.
///
/// The JSON at an episode's `segmentsURL` is fetched once per episode per run and kept in Caches, keyed by the
/// episode and the URL, so a changed URL is fetched again and an episode already seen has its segments before the
/// network answers. Every failure ends in "no segments": playback never waits for or complains about them.
@MainActor
final class SegmentStore {
    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Segments", isDirectory: true)
    }

    private struct Key: Hashable {
        let episodeID: EpisodeID
        let url: URL
    }

    private struct Downloaded: Sendable {
        let data: Data
        let segments: [ListeningSegment]
    }

    private let session: URLSession
    private let directory: URL
    /// Segments fetched this run; an episode in here isn't fetched again.
    private var fetched: [Key: [ListeningSegment]] = [:]
    private var inFlight: [Key: Task<Downloaded?, Never>] = [:]

    init(session: URLSession = .shared, directory: URL = SegmentStore.defaultDirectory) {
        self.session = session
        self.directory = directory
    }

    /// What is already known without the network: this run's fetch, or the copy kept from an earlier one. nil when
    /// the episode has no segments URL or nothing is stored for it.
    func cachedSegments(for episode: StoredEpisode) -> [ListeningSegment]? {
        guard let url = episode.segmentsURL else { return nil }
        let key = Key(episodeID: episode.id, url: url)
        if let segments = fetched[key] { return segments }
        return readCache(for: key)
    }

    /// The episode's segments, fetched when this run hasn't yet. A failed fetch gives the kept copy, or none.
    func segments(for episode: StoredEpisode) async -> [ListeningSegment] {
        guard let url = episode.segmentsURL else { return [] }
        let key = Key(episodeID: episode.id, url: url)
        if let segments = fetched[key] { return segments }
        let task: Task<Downloaded?, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task { [session] in await Self.download(url, with: session) }
            inFlight[key] = task
        }
        let downloaded = await task.value
        inFlight[key] = nil
        guard let downloaded else { return readCache(for: key) ?? [] }
        if fetched[key] == nil {
            fetched[key] = downloaded.segments
            writeCache(downloaded.data, for: key)
        }
        return downloaded.segments
    }

    private nonisolated static func download(_ url: URL, with session: URLSession) async -> Downloaded? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let segments = ListeningSegmentsParser.parse(data) else { return nil }
        return Downloaded(data: data, segments: segments)
    }

    // MARK: Disk

    private func fileURL(for key: Key) -> URL {
        let name = "\(key.episodeID.feedID.rawValue)\n\(key.episodeID.guid)\n\(key.url.absoluteString)"
        let digest = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).json")
    }

    private func readCache(for key: Key) -> [ListeningSegment]? {
        guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        return ListeningSegmentsParser.parse(data)
    }

    /// Best effort: the OS may purge Caches at any time, and a copy that can't be kept is only a refetch next run.
    private func writeCache(_ data: Data, for key: Key) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: key), options: .atomic)
    }
}
