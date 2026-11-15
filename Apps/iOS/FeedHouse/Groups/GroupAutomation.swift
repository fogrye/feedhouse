import FeedHouseCore
import Foundation

/// Group settings that act outside Up Next: Keep on Apple Watch's catalog feeds.
enum GroupAutomation {
    /// Feeds of the followed podcasts that belong to a group that keeps its latest episodes on Apple Watch, for
    /// the companion catalog. Sorted, so the catalog's digest only changes when the set does.
    static func keptFeedIDs(groups: [PodcastGroup], podcasts: [StoredPodcast]) -> [FeedID] {
        let kept = Set(groups.filter(\.keepsOnWatch).flatMap(\.podcastGUIDs))
        guard !kept.isEmpty else { return [] }
        return CompanionCatalog.normalized(podcasts.filter { kept.contains($0.podcastGUID) }.map(\.feedID))
    }
}
