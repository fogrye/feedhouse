import Foundation
import FeedHouseCore

/// Keeps the newest unplayed episodes of the feeds the iPhone's groups keep "on Apple Watch" downloaded. It runs
/// once after each complete catalog import, so it adds no timers, polling or launch-time work: the downloads
/// themselves go through the existing background session. It removes only downloads it started, and remembers
/// them across launches.
@MainActor
final class WatchKeptDownloads {
    private let library: LibraryStore
    private let downloads: DownloadService
    private let activeEpisode: @MainActor () -> EpisodeID?
    private let defaults: UserDefaults

    /// The episodes this feature started downloading (JSON `[EpisodeID]`).
    static let ownedKey = "FeedHouse.watch.keptDownloads.owned"

    init(
        library: LibraryStore,
        downloads: DownloadService,
        activeEpisode: @escaping @MainActor () -> EpisodeID?,
        defaults: UserDefaults = .standard
    ) {
        self.library = library
        self.downloads = downloads
        self.activeEpisode = activeEpisode
        self.defaults = defaults
    }

    /// Brings the Watch's downloads in line with the catalog's kept feeds.
    func reconcile(keptFeeds: [FeedID]) async {
        let owned = storedOwned()
        // With nothing kept and nothing owned the library isn't read at all.
        guard !keptFeeds.isEmpty || !owned.isEmpty else { return }
        let inFlight = Set(downloads.items.values.compactMap { item -> EpisodeID? in
            switch item.state {
            case .queued, .downloading: item.episodeID
            case .downloaded, .failed, .cancelled: nil
            }
        })
        // Only the kept feeds' and owned downloads' episodes matter; the rest of the library is never copied.
        let relevantFeeds = Set(keptFeeds).union(owned.lazy.map(\.feedID))
        let relevant = library.allEpisodes.filter { relevantFeeds.contains($0.id.feedID) }
        let plan = CompanionKeptDownloads.plan(
            keptFeeds: Set(keptFeeds), episodes: relevant,
            inFlight: inFlight, owned: owned, current: activeEpisode()
        )
        for episodeID in plan.remove {
            await downloads.remove(episodeID)
        }
        for episodeID in plan.download {
            guard let episode = library.episode(id: episodeID) else { continue }
            downloads.start(episode)
        }
        store(plan.owned)
    }

    private func storedOwned() -> Set<EpisodeID> {
        guard let data = defaults.data(forKey: Self.ownedKey),
              let ids = try? JSONDecoder().decode([EpisodeID].self, from: data) else { return [] }
        return Set(ids)
    }

    private func store(_ owned: Set<EpisodeID>) {
        if owned.isEmpty {
            defaults.removeObject(forKey: Self.ownedKey)
            return
        }
        let ordered = owned.sorted { ($0.feedID.rawValue, $0.guid) < ($1.feedID.rawValue, $1.guid) }
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        defaults.set(data, forKey: Self.ownedKey)
    }
}
