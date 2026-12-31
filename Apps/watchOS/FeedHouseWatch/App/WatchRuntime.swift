import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class WatchRuntime {
    let library: LibraryStore
    let downloads: DownloadService
    let artwork: ArtworkStore
    let player: WatchPlayer
    let rss: RSSClient
    @ObservationIgnored private var refreshing = Set<FeedID>()
    @ObservationIgnored private var lastDownloadRestore: Date?

    private init(library: LibraryStore, downloads: DownloadService, rss: RSSClient, artwork: ArtworkStore) {
        self.library = library
        self.downloads = downloads
        self.rss = rss
        self.artwork = artwork
        player = WatchPlayer(library: library, downloads: downloads)
        library.onListeningStateChanged = { [weak player] change in
            player?.handleListeningChange(change)
        }
    }

    static func load() async throws -> WatchRuntime {
        #if DEBUG
        if let scenario = WatchFixtures.scenario {
            let root = try WatchFixtures.directory().appendingPathComponent(scenario.rawValue, isDirectory: true)
            let storeURL = root.appendingPathComponent("Library.store")
            let shouldSeed = WatchFixtures.resets || !FileManager.default.fileExists(atPath: storeURL.path)
            if WatchFixtures.resets && FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let library = try await LibraryStore.open(storeURL: storeURL)
            let downloads = try DownloadService(library: library,
                                                directory: root.appendingPathComponent("Downloads", isDirectory: true),
                                                sessionConfiguration: WatchFixtures.configuration(),
                                                freeBytes: { 100_000_000 })
            if shouldSeed { try await WatchFixtures.seed(scenario, library: library, downloads: downloads) }
            downloads.restore()
            return WatchRuntime(library: library, downloads: downloads, rss: WatchFixtures.rssClient(),
                                artwork: .watch(directory: root.appendingPathComponent("Artwork", isDirectory: true)))
        }
        #endif
        try resetForCatalog()
        let library = try await LibraryStore.open()
        // A watch-only background identifier keeps transfers independent of iPhone transfers.
        let configuration = URLSessionConfiguration.background(
            withIdentifier: "xyz.kuvshynov.FeedHouse.watch.downloads")
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        let downloads = try DownloadService(library: library, sessionConfiguration: configuration)
        downloads.restore()
        return WatchRuntime(library: library, downloads: downloads,
                            rss: RSSClient(parser: RSSFeedParser(episodeLimit: 50)), artwork: .watch())
    }

    /// Libraries from before the iPhone's catalog have their own feed IDs, which match nothing on the iPhone.
    /// Removed once, before the store opens, and rebuilt from the next catalog.
    private static func resetForCatalog() throws {
        let key = "FeedHouse.watch.catalogVersion"
        guard UserDefaults.standard.integer(forKey: key) < 1 else { return }
        let support = URL.applicationSupportDirectory
        for name in ["Library.store", "Library.store-shm", "Library.store-wal", "Downloads"] {
            let url = support.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        for stale in ["FeedHouse.watch.companion.pendingListening", "FeedHouse.watch.companion.pendingFeeds"] {
            UserDefaults.standard.removeObject(forKey: stale)
        }
        UserDefaults.standard.set(1, forKey: key)
    }

    /// On its own the watch checks feeds only while the iPhone hasn't sent a catalog for a while; a refresh the
    /// listener asks for always runs. It keeps only a feed's newest episodes. A failing feed doesn't stop the
    /// others; the first error is thrown once every candidate ran.
    func refresh(feedID: FeedID? = nil, force: Bool = false) async throws {
        guard force || feedID != nil || !WatchCompanion.catalogIsRecent else { return }
        let date = Date()
        let candidates = try await library.feedRefreshCandidates(now: date,
                                                                  feedIDs: feedID.map { [$0] },
                                                                  force: feedID != nil)
        var firstError: Error?
        for candidate in candidates {
            guard refreshing.insert(candidate.feedID).inserted else { continue }
            defer { refreshing.remove(candidate.feedID) }
            do {
                guard try await library.beginFeedAttempt(feedID: candidate.feedID, at: Date(),
                                                         force: feedID != nil) else { continue }
            } catch {
                firstError = firstError ?? error
                continue
            }
            do {
                let outcome = try await rss.fetch(url: candidate.url, validators: candidate.validators,
                                                  now: Date(), cachePolicy: .reloadIgnoringLocalCacheData)
                switch outcome {
                case .modified(let podcast, let metadata):
                    try await library.commitFeedRefresh(feedID: candidate.feedID,
                                                        outcome: .modified(Self.newest(podcast), metadata), at: Date(),
                                                        alertsAuthorized: false)
                case .notModified(let metadata):
                    try await library.commitFeedRefresh(feedID: candidate.feedID,
                                                        outcome: .notModified(metadata), at: Date(),
                                                        alertsAuthorized: false)
                case .failure(let failure, let metadata):
                    try await library.commitFeedRefresh(feedID: candidate.feedID,
                                                        outcome: .failed(metadata?.retryAfter), at: Date(),
                                                        alertsAuthorized: false)
                    throw WatchRefreshError.feed(String(describing: failure))
                }
            } catch {
                if !(error is WatchRefreshError) {
                    try? await library.commitFeedRefresh(feedID: candidate.feedID,
                                                         outcome: .failed(nil), at: Date(), alertsAuthorized: false)
                }
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Episodes the feed no longer lists stay stored, so dropping the older ones here never removes any.
    private static func newest(_ podcast: Podcast) -> Podcast {
        Podcast(requestedURL: podcast.requestedURL, effectiveURL: podcast.effectiveURL, title: podcast.title,
                author: podcast.author, description: podcast.description, artworkURL: podcast.artworkURL,
                websiteURL: podcast.websiteURL, categories: podcast.categories, copyright: podcast.copyright,
                declaredGUID: podcast.declaredGUID, language: podcast.language, provider: podcast.provider,
                episodes: Array(podcast.episodes
                    .sorted { ($0.publicationDate ?? .distantPast) > ($1.publicationDate ?? .distantPast) }
                    .prefix(10)))
    }

    func background() async {
        await player.checkpoint()
        await library.flushPersistence()
    }

    /// Artwork maintenance reads and decodes every cached file, and a restore walks every stored download, so
    /// neither runs on each wrist raise: the cache once a day (persisted, so relaunches don't repeat it), the
    /// downloads at launch and then hourly. Download progress and completions arrive through the session's
    /// delegate, so a restore between them finds nothing new.
    func activate() {
        let now = Date()
        if lastDownloadRestore.map({ now.timeIntervalSince($0) >= 3_600 }) ?? true {
            lastDownloadRestore = now
            downloads.restore()
        }
        let defaults = UserDefaults.standard
        let lastMaintenance = defaults.object(forKey: Self.artworkMaintenanceKey) as? Date
        if lastMaintenance.map({ now.timeIntervalSince($0) >= 86_400 }) ?? true {
            defaults.set(now, forKey: Self.artworkMaintenanceKey)
            Task(priority: .utility) { [artwork] in await artwork.maintain() }
        }
        Task { try? await refresh() }
    }

    private static let artworkMaintenanceKey = "FeedHouse.watch.artworkMaintainedAt"
}

private enum WatchRefreshError: LocalizedError {
    case feed(String)
    var errorDescription: String? {
        switch self { case .feed(let description): "Feed refresh failed: \(description)" }
    }
}
