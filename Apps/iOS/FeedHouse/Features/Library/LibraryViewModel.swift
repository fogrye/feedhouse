import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class LibraryViewModel {
    var searchText = ""
    var unfollowFailed = false
    var pendingUnfollows: Set<FeedID> = []

    enum Filter: Equatable {
        case all
        case downloaded
        case unplayed
        case group(UUID)
    }

    var filter = Filter.all
    /// Shelf groups with something to play; the others get no play button.
    func groupsWithLineup(_ shelf: [GroupShelfItem], planner: UpNextPlanner) -> Set<UUID> {
        Set(shelf.compactMap { (planner.summaries[$0.id]?.count ?? 0) > 0 ? $0.id : nil })
    }

    /// Resets a group filter whose group no longer exists, so the filter button isn't tinted over an unfiltered list.
    func dropMissingGroupFilter(groupIDs: [UUID]) {
        if case .group(let id) = filter, !groupIDs.contains(id) { filter = .all }
    }

    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isFiltering: Bool { filter != .all }

    /// Tapping the active group again clears it; the other choices are plain selections.
    func toggleGroupFilter(_ id: UUID) {
        filter = filter == .group(id) ? .all : .group(id)
    }

    /// The library list after the search and the filter. Downloaded reads the download keys' feeds, never episodes.
    func podcasts(in libraryStore: LibraryStore, groups: GroupLibrary) -> [StoredPodcast] {
        let searched = podcasts(in: libraryStore)
        switch filter {
        case .all:
            return searched
        case .downloaded:
            let feeds = Set(libraryStore.downloads.keys.map(\.feedID))
            return searched.filter { feeds.contains($0.feedID) }
        case .unplayed:
            let counts = libraryStore.libraryList.recentUnplayedCountByFeed
            return searched.filter { (counts[$0.feedID] ?? 0) > 0 }
        case .group(let id):
            guard let group = groups.group(id: id) else { return searched }
            let members = Set(group.podcastGUIDs)
            return searched.filter { members.contains($0.podcastGUID) }
        }
    }

    /// Name of the group being filtered by, for the empty result.
    func filteredGroupName(in groups: GroupLibrary) -> String? {
        if case .group(let id) = filter { return groups.group(id: id)?.name }
        return nil
    }

    func podcasts(in libraryStore: LibraryStore) -> [StoredPodcast] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return libraryStore.libraryList.podcasts }
        return libraryStore.libraryList.podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    func studioName(
        for podcast: StoredPodcast, directory: StudioDirectory, libraryStore: LibraryStore
    ) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return directory.podcasts(for: author, library: libraryStore.podcasts).count > 1
            ? author : nil
    }

    func unfollow(_ podcast: StoredPodcast, libraryStore: LibraryStore) {
        guard pendingUnfollows.insert(podcast.feedID).inserted else { return }
        Task { @MainActor in
            defer { pendingUnfollows.remove(podcast.feedID) }
            do {
                try await libraryStore.unfollow(feedID: podcast.feedID)
            } catch {
                unfollowFailed = true
            }
        }
    }
}
