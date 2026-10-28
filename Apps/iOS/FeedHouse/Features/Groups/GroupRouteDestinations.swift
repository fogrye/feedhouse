import SwiftUI

extension View {
    /// The group screens any tab's root can push: a group, its settings and the settings' sub-screens, the groups
    /// list and New Group.
    func groupRouteDestinations(
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void
    ) -> some View {
        navigationDestination(for: GroupRoute.self) { route in
            GroupDetailView(groupID: route.id, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(for: GroupSettingsRoute.self) { route in
            GroupSettingsView(groupID: route.id, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(for: GroupSettingsPage.self) { page in
            switch page {
            case .name(let id): GroupNameView(groupID: id)
            case .podcastOrder(let id): PodcastOrderView(groupID: id)
            case .queueRotation(let id): QueueRotationView(groupID: id)
            case .episodeFilters(let id): EpisodeFiltersView(groupID: id)
            case .downloads(let id): GroupDownloadsView(groupID: id)
            }
        }
        .navigationDestination(for: GroupsListRoute.self) { _ in
            GroupsListView(onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(for: NewGroupRoute.self) { route in
            NewGroupView(route: route, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }
}
