import Foundation

/// A group's detail screen.
struct GroupRoute: Hashable {
    let id: UUID
}

/// A group's settings screen.
struct GroupSettingsRoute: Hashable {
    let id: UUID
}

/// The "Your Groups" list opened from the Library shelf.
struct GroupsListRoute: Hashable {}

/// The New Group screen, optionally prefilled from a suggestion or from the podcast that started it.
struct NewGroupRoute: Hashable {
    var name: String
    var podcastGUIDs: [String]
    var suggestedCategory: String?

    init(name: String = "", podcastGUIDs: [String] = [], suggestedCategory: String? = nil) {
        self.name = name
        self.podcastGUIDs = podcastGUIDs
        self.suggestedCategory = suggestedCategory
    }
}
