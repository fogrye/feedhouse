import Observation
import PodKnotCore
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
           libraryStore.snapshot.episodes.contains(where: { $0.id == episodeID }) {
            homePath.append(EpisodeRoute(episodeID: episodeID, initiallyShowsNotes: false))
        } else {
            homePath.append(PodcastRoute(feedID: route.feedID))
        }
    }
}

extension EnvironmentValues {
    /// Appends a route to the selected tab's NavigationPath. Root screens push through it (or a value
    /// NavigationLink) instead of closure links or bound destinations, which reselecting the tab can't pop.
    @Entry var pushNavigationRoute: @MainActor (any Hashable) -> Void = { _ in }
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
    }
}
