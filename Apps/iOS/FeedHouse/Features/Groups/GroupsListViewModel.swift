import FeedHouseCore
import Foundation
import Observation

@MainActor @Observable
final class GroupsListViewModel {
    var isReordering = false

    func groups(in libraryStore: LibraryStore, groups: GroupLibrary) -> [GroupShelfItem] {
        GroupShelfItem.items(groups: groups.groups, podcasts: libraryStore.podcasts)
    }

    /// Suggestions are hidden while reordering: the screen then shows only the list being moved.
    func suggestions(in libraryStore: LibraryStore, groups: GroupLibrary) -> [GroupSuggestionItem] {
        guard !isReordering else { return [] }
        return GroupSuggestionItem.items(
            podcasts: libraryStore.podcasts,
            groups: groups.groups,
            dismissedCategories: groups.dismissedSuggestionCategories
        )
    }

    func togglePin(_ item: GroupShelfItem, groups: GroupLibrary) {
        groups.setPinned(!item.isPinned, for: item.id)
    }

    func move(from offsets: IndexSet, to destination: Int, groups: GroupLibrary) {
        groups.moveGroups(fromOffsets: offsets, toOffset: destination)
    }
}
