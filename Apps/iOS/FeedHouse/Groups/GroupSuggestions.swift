import FeedHouseCore
import Foundation

/// Followed podcasts of one top-level category that belong to no group yet.
struct GroupSuggestion: Equatable, Identifiable, Sendable {
    let category: String
    let podcastGUIDs: [String]
    var id: String { category }
}

/// The group a followed podcast could join, and the category they share.
struct GroupBannerMatch: Equatable, Sendable {
    let groupID: UUID
    let groupName: String
    let category: String
}

/// Pure suggestion rules. Inputs are the followed podcasts only, so nothing here touches the episode table.
enum GroupSuggestions {
    /// Buckets ungrouped podcasts by top-level category. A bucket needs two podcasts, a category the listener hasn't
    /// dismissed, and a name no existing group already uses.
    static func suggestions(
        podcasts: [StoredPodcast], groups: [PodcastGroup], dismissedCategories: Set<String>
    ) -> [GroupSuggestion] {
        let grouped = Set(groups.lazy.flatMap(\.podcastGUIDs))
        let takenNames = Set(groups.map { $0.name.lowercased() })
        var order: [String] = []
        var buckets: [String: [String]] = [:]
        for podcast in podcasts where !grouped.contains(podcast.podcastGUID) {
            guard let category = podcast.categories.first.map(topLevelName) else { continue }
            if buckets[category] == nil { order.append(category) }
            buckets[category, default: []].append(podcast.podcastGUID)
        }
        return order
            .compactMap { category -> GroupSuggestion? in
                guard let guids = buckets[category], guids.count >= 2,
                      !dismissedCategories.contains(category),
                      !takenNames.contains(category.lowercased()) else { return nil }
                return GroupSuggestion(category: category, podcastGUIDs: guids)
            }
            .sorted {
                $0.podcastGUIDs.count != $1.podcastGUIDs.count
                    ? $0.podcastGUIDs.count > $1.podcastGUIDs.count
                    : $0.category.localizedCaseInsensitiveCompare($1.category) == .orderedAscending
            }
    }

    /// For a followed podcast in no group: the group whose followed members most often share one of its category
    /// names (leaf names first, then top-level names). Earlier groups win ties.
    static func bannerMatch(
        for podcast: StoredPodcast, followed: [StoredPodcast], groups: [PodcastGroup], dismissedPodcasts: Set<String>
    ) -> GroupBannerMatch? {
        guard !dismissedPodcasts.contains(podcast.podcastGUID),
              !groups.contains(where: { $0.podcastGUIDs.contains(podcast.podcastGUID) }) else { return nil }
        let categoriesByGUID = Dictionary(
            followed.map { ($0.podcastGUID, $0.categories) }, uniquingKeysWith: { first, _ in first }
        )
        let extractors: [(PodcastCategory) -> String] = [{ $0.name }, topLevelName]
        for name in extractors {
            let own = podcast.categories.map(name)
            var best: (group: PodcastGroup, category: String, count: Int)?
            for group in groups {
                var counts: [String: Int] = [:]
                for guid in group.podcastGUIDs {
                    guard let categories = categoriesByGUID[guid] else { continue }
                    let shared = Set(categories.map(name)).intersection(own)
                    for category in shared { counts[category, default: 0] += 1 }
                }
                // Podcast's own category order decides which shared name labels the banner.
                guard let category = own.first(where: { counts[$0] != nil && counts[$0] == counts.values.max() }),
                      let count = counts[category], count > (best?.count ?? 0) else { continue }
                best = (group, category, count)
            }
            if let best {
                return GroupBannerMatch(groupID: best.group.id, groupName: best.group.name, category: best.category)
            }
        }
        return nil
    }

    private static func topLevelName(_ category: PodcastCategory) -> String {
        category.parent ?? category.name
    }
}
