import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class WatchRuntime {
    let library: LibraryStore
    let downloads: DownloadService
    let player: WatchPlayer
    let rss: RSSClient
    @ObservationIgnored private var refreshing = Set<FeedID>()

    private init(library: LibraryStore, downloads: DownloadService, rss: RSSClient) {
        self.library = library
        self.downloads = downloads
        self.rss = rss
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
            return WatchRuntime(library: library, downloads: downloads, rss: WatchFixtures.rssClient())
        }
        #endif
        let library = try await LibraryStore.open()
        // A watch-only background identifier keeps transfers independent of iPhone transfers.
        let configuration = URLSessionConfiguration.background(
            withIdentifier: "xyz.kuvshynov.FeedHouse.watch.downloads")
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        let downloads = try DownloadService(library: library, sessionConfiguration: configuration)
        downloads.restore()
        return WatchRuntime(library: library, downloads: downloads, rss: RSSClient())
    }

    func refresh(feedID: FeedID? = nil) async throws {
        let date = Date()
        let candidates = try await library.feedRefreshCandidates(now: date,
                                                                  feedIDs: feedID.map { [$0] },
                                                                  force: feedID != nil)
        for candidate in candidates {
            guard refreshing.insert(candidate.feedID).inserted else { continue }
            defer { refreshing.remove(candidate.feedID) }
            guard try await library.beginFeedAttempt(feedID: candidate.feedID, at: Date(),
                                                     force: feedID != nil) else { continue }
            do {
                let outcome = try await rss.fetch(url: candidate.url, validators: candidate.validators,
                                                  now: Date(), cachePolicy: .reloadIgnoringLocalCacheData)
                switch outcome {
                case .modified(let podcast, let metadata):
                    try await library.commitFeedRefresh(feedID: candidate.feedID,
                                                        outcome: .modified(podcast, metadata), at: Date(),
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
                throw error
            }
        }
    }

    func background() async {
        await player.checkpoint()
        await library.flushPersistence()
    }

    func activate() async {
        downloads.restore()
        try? await refresh()
    }
}

private enum WatchRefreshError: LocalizedError {
    case feed(String)
    var errorDescription: String? {
        switch self { case .feed(let description): "Feed refresh failed: \(description)" }
    }
}
