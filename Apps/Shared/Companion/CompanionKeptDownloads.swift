import Foundation
import FeedHouseCore

/// Which episodes the Watch downloads for the feeds the iPhone's groups keep on it, and which of its own
/// downloads it drops. Pure, so the choice is tested without a Watch; `WatchKeptDownloads` applies it after each
/// catalog import.
enum CompanionKeptDownloads {
    /// Newest unplayed episodes kept per feed.
    static let episodesPerFeed = 2

    struct Plan: Equatable, Sendable {
        /// Episodes to start downloading, newest first.
        var download: [EpisodeID]
        /// Downloads this feature made that are no longer wanted: played, pushed out of the newest two, or their
        /// feed is no longer kept.
        var remove: [EpisodeID]
        /// The downloads this feature owns after the plan runs. Only these are ever removed, so a download the
        /// listener started on the Watch stays until they remove it.
        var owned: Set<EpisodeID>
    }

    /// The newest `episodesPerFeed` unplayed episodes of each kept feed, newest first.
    static func wantedEpisodes(keptFeeds: Set<FeedID>, episodes: [StoredEpisode]) -> [EpisodeID] {
        guard !keptFeeds.isEmpty else { return [] }
        let candidates = episodes.filter { keptFeeds.contains($0.id.feedID) && !$0.isPlayed }
        return Dictionary(grouping: candidates, by: \.id.feedID).values.flatMap { feedEpisodes in
            feedEpisodes.sorted(by: newer).prefix(episodesPerFeed)
        }
        .sorted(by: newer)
        .map(\.id)
    }

    private static func newer(_ lhs: StoredEpisode, _ rhs: StoredEpisode) -> Bool {
        let (left, right) = (lhs.publicationDate ?? .distantPast, rhs.publicationDate ?? .distantPast)
        return left == right ? lhs.id.guid < rhs.id.guid : left > right
    }

    /// - Parameters:
    ///   - keptFeeds: the feeds of the iPhone's catalog `keptFeedIDs`.
    ///   - episodes: every episode the Watch library holds.
    ///   - inFlight: episodes queued or downloading right now.
    ///   - owned: the downloads this feature started earlier.
    ///   - current: the episode the Watch is playing; its download stays until the next plan.
    static func plan(
        keptFeeds: Set<FeedID>,
        episodes: [StoredEpisode],
        inFlight: Set<EpisodeID>,
        owned: Set<EpisodeID>,
        current: EpisodeID?
    ) -> Plan {
        let wanted = wantedEpisodes(keptFeeds: keptFeeds, episodes: episodes)
        let wantedSet = Set(wanted)
        let held = Set(episodes.lazy.filter { $0.download != nil }.map(\.id)).union(inFlight)
        let download = wanted.filter { !held.contains($0) }
        var remove: [EpisodeID] = []
        var stillOwned = Set<EpisodeID>()
        for id in owned {
            // Gone already (removed by the listener, a failed transfer, a pruned episode): nothing to own.
            guard held.contains(id) else { continue }
            if wantedSet.contains(id) || id == current {
                stillOwned.insert(id)
            } else {
                remove.append(id)
            }
        }
        return Plan(
            download: download,
            remove: remove.sorted { ($0.feedID.rawValue, $0.guid) < ($1.feedID.rawValue, $1.guid) },
            owned: stillOwned.union(download)
        )
    }
}
