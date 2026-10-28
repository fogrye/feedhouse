import FeedHouseCore
import Foundation
import Observation

@MainActor @Observable
final class NewGroupViewModel {
    var name: String
    var searchText = ""
    /// Chosen podcasts in the order they were picked; the group plays them in this order.
    private(set) var selectedGUIDs: [String]
    let suggestedCategory: String?
    private var didCreate = false
    /// The stored groups can't be read, so nothing could be created ("Couldn't Create Group").
    var creationFailed = false

    /// Podcasts the screen opened with (a suggestion, or the podcast New Group… came from); they're listed first,
    /// fixed at opening so rows don't jump while the listener ticks.
    private let prefilledGUIDs: Set<String>

    init(route: NewGroupRoute) {
        name = route.name
        selectedGUIDs = route.podcastGUIDs
        prefilledGUIDs = Set(route.podcastGUIDs)
        suggestedCategory = route.suggestedCategory
    }

    var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canCreate: Bool {
        !trimmedName.isEmpty && !didCreate
    }

    /// "Suggested because these podcasts share the <C> category. Podcasts can belong to more than one group."
    var footer: String {
        let note = "Podcasts can belong to more than one group."
        guard let suggestedCategory else { return note }
        return "Suggested because these podcasts share the \(suggestedCategory) category. \(note)"
    }

    func isSelected(_ guid: String) -> Bool {
        selectedGUIDs.contains(guid)
    }

    func toggle(_ guid: String) {
        if let index = selectedGUIDs.firstIndex(of: guid) {
            selectedGUIDs.remove(at: index)
        } else {
            selectedGUIDs.append(guid)
        }
    }

    /// Followed podcasts the search matches: the ones the screen opened with first, then library order.
    func podcasts(in libraryStore: LibraryStore) -> [StoredPodcast] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let followed = libraryStore.libraryList.podcasts
        let matching = query.isEmpty ? followed : followed.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
        guard !prefilledGUIDs.isEmpty else { return matching }
        return matching.filter { prefilledGUIDs.contains($0.podcastGUID) }
            + matching.filter { !prefilledGUIDs.contains($0.podcastGUID) }
    }

    /// Prefilled GUIDs may name podcasts that are no longer followed; they are neither counted nor saved.
    func selection(in libraryStore: LibraryStore) -> [String] {
        let followed = Set(libraryStore.podcasts.map(\.podcastGUID))
        return selectedGUIDs.filter { followed.contains($0) }
    }

    /// Creates the group once; `nil` when the name is empty, it was already created, or groups can't be changed
    /// right now (`creationFailed`, and the screen stays so the listener can try again).
    func create(in groups: GroupLibrary, libraryStore: LibraryStore) -> PodcastGroup? {
        guard canCreate else { return nil }
        guard let group = groups.createGroup(name: trimmedName, podcastGUIDs: selection(in: libraryStore)) else {
            creationFailed = true
            return nil
        }
        didCreate = true
        return group
    }
}
