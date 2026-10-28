import FeedHouseCore
import Foundation

/// What a shelf card or list row needs to draw a group: small values, so the Home, Library and Groups lists can
/// compare it cheaply and redraw only the rows that changed.
struct GroupShelfItem: Identifiable, Equatable {
    let id: UUID
    let name: String
    let memberCount: Int
    let artworkURLs: [URL?]
    let isPinned: Bool
    let episodeOrder: GroupEpisodeOrder

    /// "3 podcasts · Newest first".
    var subtitle: String {
        "\(Self.podcastCount(memberCount)) · \(GroupFormat.label(episodeOrder))"
    }

    /// "1 podcast", "3 podcasts", "No podcasts".
    static func podcastCount(_ count: Int) -> String {
        count == 0 ? "No podcasts" : "\(count) podcast\(count == 1 ? "" : "s")"
    }

    /// Followed members only, in group order; the first three covers feed the artwork stack.
    static func items(groups: [PodcastGroup], podcasts: [StoredPodcast]) -> [GroupShelfItem] {
        let podcastsByGUID = Dictionary(podcasts.map { ($0.podcastGUID, $0) }, uniquingKeysWith: { first, _ in first })
        return groups.map { group in
            let members = group.podcastGUIDs.compactMap { podcastsByGUID[$0] }
            return GroupShelfItem(
                id: group.id,
                name: group.name,
                memberCount: members.count,
                artworkURLs: members.prefix(3).map(\.artworkURL),
                isPinned: group.isPinned,
                episodeOrder: group.rules.episodeOrder
            )
        }
    }

    /// Cover URLs of the followed podcasts behind `guids`, for suggestion cards and rows.
    static func artworkURLs(for guids: [String], podcasts: [StoredPodcast]) -> [URL?] {
        let podcastsByGUID = Dictionary(podcasts.map { ($0.podcastGUID, $0) }, uniquingKeysWith: { first, _ in first })
        return guids.prefix(3).compactMap { podcastsByGUID[$0] }.map(\.artworkURL)
    }
}

/// A suggested group with the artwork of its podcasts.
struct GroupSuggestionItem: Identifiable, Equatable {
    let category: String
    let podcastGUIDs: [String]
    let artworkURLs: [URL?]
    var id: String { category }

    /// "4 podcasts you follow".
    var followedSubtitle: String {
        "\(podcastGUIDs.count) podcast\(podcastGUIDs.count == 1 ? "" : "s") you follow"
    }

    /// "Suggested · 4 podcasts", the subtitle of the suggestion card on the Library shelf.
    var suggestedSubtitle: String {
        "Suggested · \(GroupShelfItem.podcastCount(podcastGUIDs.count))"
    }

    var route: NewGroupRoute {
        NewGroupRoute(name: category, podcastGUIDs: podcastGUIDs, suggestedCategory: category)
    }

    static func items(
        podcasts: [StoredPodcast], groups: [PodcastGroup], dismissedCategories: Set<String>
    ) -> [GroupSuggestionItem] {
        GroupSuggestions.suggestions(podcasts: podcasts, groups: groups, dismissedCategories: dismissedCategories)
            .map {
                GroupSuggestionItem(
                    category: $0.category,
                    podcastGUIDs: $0.podcastGUIDs,
                    artworkURLs: GroupShelfItem.artworkURLs(for: $0.podcastGUIDs, podcasts: podcasts)
                )
            }
    }
}
