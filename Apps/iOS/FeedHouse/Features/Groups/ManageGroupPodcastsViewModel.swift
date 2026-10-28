import FeedHouseCore
import Foundation
import Observation

/// Transient state of the Manage Podcasts sheet: what is ticked and what the search says. Nothing reaches the
/// group until Done.
@MainActor @Observable
final class ManageGroupPodcastsViewModel {
    let groupID: UUID
    let groupName: String
    /// Followed podcasts as the sheet opened: the group's members in their order, then the rest by title. Rows keep
    /// this order while ticking, so nothing jumps under the finger.
    let rowOrder: [String]
    var searchText = ""
    /// Ticked podcasts, in the order the group will play them: existing members first, new ones as they are ticked.
    private(set) var selection: [String]
    private let followedGUIDs: Set<String>

    init(group: PodcastGroup, podcasts: [StoredPodcast]) {
        groupID = group.id
        groupName = group.name
        followedGUIDs = Set(podcasts.map(\.podcastGUID))
        let members = GroupMembers.followed(in: group, podcasts: podcasts).map(\.podcastGUID)
        selection = members
        let memberSet = Set(members)
        let others = podcasts
            .filter { !memberSet.contains($0.podcastGUID) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map(\.podcastGUID)
        rowOrder = members + others
    }

    var selectedCount: Int { selection.count }

    func isSelected(_ guid: String) -> Bool {
        selection.contains(guid)
    }

    func toggle(_ guid: String) {
        if let index = selection.firstIndex(of: guid) {
            selection.remove(at: index)
        } else {
            selection.append(guid)
        }
    }

    /// Whether the search field's text names `podcast`; an empty search names every podcast.
    func matchesSearch(_ podcast: StoredPodcast) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return podcast.title.localizedCaseInsensitiveContains(query)
            || (podcast.author?.localizedCaseInsensitiveContains(query) ?? false)
    }

    /// Writes the membership: podcasts the group no longer follows keep their place, kept members keep their order,
    /// newly ticked ones follow at the end.
    func commit(to groups: GroupLibrary) {
        let ticked = Set(selection)
        groups.update(groupID) { group in
            var seen = Set<String>()
            var kept = group.podcastGUIDs.filter { guid in
                (!followedGUIDs.contains(guid) || ticked.contains(guid)) && seen.insert(guid).inserted
            }
            kept += selection.filter { seen.insert($0).inserted }
            group.podcastGUIDs = kept
        }
    }
}
