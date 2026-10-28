import Observation
import FeedHouseCore
import SwiftUI

@MainActor
@Observable
final class AppShellViewModel {
    struct EpisodeRoute: Hashable {
        let episodeID: EpisodeID
        var initiallyShowsNotes = false
    }

    struct PodcastRoute: Hashable {
        let feedID: FeedID
        var scrollToLatestEpisodes = false
    }

    var selection = PlaybackDockTab.home
    var homePath = NavigationPath()
    var libraryPath = NavigationPath()
    var upNextPath = NavigationPath()
    var settingsPath = NavigationPath()
    let playerPresentation = PlayerMorphPresentationState()
    private(set) var isPlaybackDockCompact = false
    private(set) var isPlaybackDockHidden = false

    func updatePlaybackDock(for direction: PlaybackDockScrollDirection, hasPlayer: Bool) {
        switch direction {
        case .downward:
            guard hasPlayer else { return }
            setPlaybackDockCompact(true)
        case .top:
            setPlaybackDockCompact(false)
        }
    }

    func setPlaybackDockCompact(_ isCompact: Bool) {
        guard isPlaybackDockCompact != isCompact else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            isPlaybackDockCompact = isCompact
        }
    }

    func setPlaybackDockHidden(_ isHidden: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) {
            isPlaybackDockHidden = isHidden
        }
    }

    func selectDockTab(_ tab: PlaybackDockTab) {
        guard selection == tab else {
            selection = tab
            return
        }
        if isPlaybackDockCompact {
            setPlaybackDockCompact(false)
            return
        }
        switch tab {
        case .home: homePath = NavigationPath()
        case .library: libraryPath = NavigationPath()
        case .upNext: upNextPath = NavigationPath()
        case .settings: settingsPath = NavigationPath()
        }
    }

    /// Root screens push through the tab's path, so reselecting the tab pops them with the usual animation.
    func push(_ route: any Hashable) {
        switch selection {
        case .home: homePath.append(route)
        case .library: libraryPath.append(route)
        case .upNext: upNextPath.append(route)
        case .settings: settingsPath.append(route)
        }
    }

    /// Swaps the screen on top of the selected tab's path for another (New Group → the group it created).
    func replaceTop(with route: any Hashable) {
        switch selection {
        case .home:
            if !homePath.isEmpty { homePath.removeLast() }
            homePath.append(route)
        case .library:
            if !libraryPath.isEmpty { libraryPath.removeLast() }
            libraryPath.append(route)
        case .upNext:
            if !upNextPath.isEmpty { upNextPath.removeLast() }
            upNextPath.append(route)
        case .settings:
            if !settingsPath.isEmpty { settingsPath.removeLast() }
            settingsPath.append(route)
        }
    }

    /// Pops every screen pushed on the selected tab (Delete Group leaves the group's screens behind it).
    func popToRoot() {
        switch selection {
        case .home: homePath = NavigationPath()
        case .library: libraryPath = NavigationPath()
        case .upNext: upNextPath = NavigationPath()
        case .settings: settingsPath = NavigationPath()
        }
    }

    func openPlayerEpisode(_ episodeID: EpisodeID, initiallyShowsNotes: Bool) {
        playerPresentation.dismiss()
        selection = .home
        homePath.append(EpisodeRoute(episodeID: episodeID, initiallyShowsNotes: initiallyShowsNotes))
    }

    func openPlayerPodcast(_ feedID: FeedID) {
        playerPresentation.dismiss()
        selection = .home
        homePath.append(PodcastRoute(feedID: feedID))
    }

    func openNotification(
        _ route: EpisodeNotificationRoute,
        notifications: EpisodeNotificationService,
        libraryStore: LibraryStore
    ) {
        notifications.pendingNavigation = nil
        playerPresentation.dismiss()
        selection = .home
        if let episodeID = route.episodeID,
           libraryStore.episode(id: episodeID) != nil {
            homePath.append(EpisodeRoute(episodeID: episodeID, initiallyShowsNotes: false))
        } else {
            homePath.append(PodcastRoute(feedID: route.feedID))
        }
    }
}

extension EnvironmentValues {
    /// Appends a route to the selected tab's NavigationPath. Root screens push through it (or a value
    /// NavigationLink) instead of closure links or bound destinations, which reselecting the tab can't pop.
    @Entry var pushNavigationRoute = PushNavigationRouteAction(viewModel: nil)
}

/// AppShell's environment actions are equal while they act on the same view model. A closure would read as a
/// new value on every AppShell update, rebuilding each screen that reads it mid-transition and making Library's
/// search bar reappear late on a pop.
protocol AppShellAction: Equatable {
    var viewModel: AppShellViewModel? { get }
}

extension AppShellAction {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.viewModel === rhs.viewModel
    }
}

struct PushNavigationRouteAction: AppShellAction {
    let viewModel: AppShellViewModel?

    @MainActor func callAsFunction(_ route: any Hashable) {
        viewModel?.push(route)
    }

    /// Pops the screen on top of the path and pushes `route` in its place.
    @MainActor func replacingTop(with route: any Hashable) {
        viewModel?.replaceTop(with: route)
    }

    /// Pops back to the root of the selected tab.
    @MainActor func popToRoot() {
        viewModel?.popToRoot()
    }
}

struct SetPlaybackDockHiddenAction: AppShellAction {
    let viewModel: AppShellViewModel?

    @MainActor func callAsFunction(_ isHidden: Bool) {
        viewModel?.setPlaybackDockHidden(isHidden)
    }
}

struct SelectPlaybackDockTabAction: AppShellAction {
    let viewModel: AppShellViewModel?

    @MainActor func callAsFunction(_ tab: PlaybackDockTab) {
        viewModel?.selectDockTab(tab)
    }
}

extension View {
    /// The episode and podcast screens any tab's root can push.
    func episodeRouteDestinations(
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void
    ) -> some View {
        navigationDestination(for: AppShellViewModel.EpisodeRoute.self) { route in
            EpisodeDetailView(
                episodeID: route.episodeID,
                initiallyShowsNotes: route.initiallyShowsNotes,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        }
        .navigationDestination(for: AppShellViewModel.PodcastRoute.self) { route in
            PodcastDetailView(
                feedID: route.feedID,
                scrollToLatestEpisodes: route.scrollToLatestEpisodes,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        }
        .groupRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
    }
}
