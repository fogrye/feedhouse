import CryptoKit
import Foundation
import FeedHouseCore

/// Finds the chapters a feed publishes as a Podcasting 2.0 JSON file (`<podcast:chapters url>`).
///
/// Works like `SegmentStore`: the JSON at an episode's `chaptersURL` is fetched once per episode per run and kept
/// in Caches, keyed by the episode and the URL, so a changed URL is fetched again and an episode already seen has
/// its chapters before the network answers. Every failure ends in "no chapters", silently.
@MainActor
final class ChaptersStore {
    static let shared = ChaptersStore()

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Chapters", isDirectory: true)
    }

    private struct Key: Hashable {
        let episodeID: EpisodeID
        let url: URL
    }

    private struct Downloaded: Sendable {
        let data: Data
        let chapters: [Chapter]
    }

    private let session: URLSession
    private let directory: URL
    /// Chapters fetched this run; an episode in here isn't fetched again.
    private var fetched: [Key: [Chapter]] = [:]
    private var inFlight: [Key: Task<Downloaded?, Never>] = [:]

    init(session: URLSession = .shared, directory: URL = ChaptersStore.defaultDirectory) {
        self.session = session
        self.directory = directory
    }

    /// What the episode shows: its own chapters from the feed, else those loaded from its JSON file, else any made
    /// from the transcript.
    static func effectiveChapters(of episode: StoredEpisode, loaded: [Chapter]) -> [Chapter] {
        episode.hasFeedChapters || loaded.isEmpty ? episode.chapters : loaded
    }

    /// What is already known without the network: this run's fetch, or the copy kept from an earlier one. nil when
    /// the episode has no chapters URL or nothing is stored for it.
    func cachedChapters(for episode: StoredEpisode) -> [Chapter]? {
        guard let url = episode.chaptersURL else { return nil }
        let key = Key(episodeID: episode.id, url: url)
        if let chapters = fetched[key] { return chapters }
        return readCache(for: key)
    }

    /// The episode's JSON chapters, fetched when this run hasn't yet. A failed fetch gives the kept copy, or none.
    func chapters(for episode: StoredEpisode) async -> [Chapter] {
        guard let url = episode.chaptersURL else { return [] }
        let key = Key(episodeID: episode.id, url: url)
        if let chapters = fetched[key] { return chapters }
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
            fetched[key] = downloaded.chapters
            writeCache(downloaded.data, for: key)
        }
        return downloaded.chapters
    }

    /// The server's content type isn't checked: the proxy answers `application/json`, not `json+chapters`.
    private nonisolated static func download(_ url: URL, with session: URLSession) async -> Downloaded? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let chapters = PodcastChaptersJSON.parse(data) else { return nil }
        return Downloaded(data: data, chapters: chapters)
    }

    // MARK: Disk

    private func fileURL(for key: Key) -> URL {
        let name = "\(key.episodeID.feedID.rawValue)\n\(key.episodeID.guid)\n\(key.url.absoluteString)"
        let digest = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).json")
    }

    private func readCache(for key: Key) -> [Chapter]? {
        guard let data = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        return PodcastChaptersJSON.parse(data)
    }

    /// Best effort: the OS may purge Caches at any time, and a copy that can't be kept is only a refetch next run.
    private func writeCache(_ data: Data, for key: Key) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: key), options: .atomic)
    }
}
