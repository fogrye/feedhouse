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

    private(set) var selection = PlaybackDockTab.home
    /// Each tab keeps its own history; the one NavigationStack shows the selected tab's, so its bar (and the
    /// glass toolbar) stays put and morphs between tabs instead of being replaced.
    private var paths: [PlaybackDockTab: NavigationPath] = [:]

    var path: NavigationPath {
        get { paths[selection] ?? NavigationPath() }
        set { paths[selection] = newValue }
    }
    let playerPresentation = PlayerMorphPresentationState()
    private(set) var isPlaybackDockCompact = false
    private(set) var isPlaybackDockHidden = false
    /// When the listener expands the dock, the scroll that was already coasting can't collapse it again, and
    /// a new drag can't either until this passes: their tap wins and they have time to pick a tab.
    private var collapseHeldUntil: ContinuousClock.Instant?
    private var collapseHeldUntilDrag = false
    private static let userExpandHold: Duration = .seconds(2)

    func updatePlaybackDock(for direction: PlaybackDockScrollDirection, hasPlayer: Bool) {
        switch direction {
        case .downward:
            guard hasPlayer, !collapseHeldUntilDrag else { return }
            if let collapseHeldUntil, ContinuousClock.now < collapseHeldUntil { return }
            collapseHeldUntil = nil
            setPlaybackDockCompact(true)
        case .top:
            setPlaybackDockCompact(false)
        case .dragBegan:
            collapseHeldUntilDrag = false
        }
    }

    /// Expansion the listener asked for, as opposed to the scroll position.
    func expandPlaybackDock() {
        collapseHeldUntil = ContinuousClock.now + Self.userExpandHold
        collapseHeldUntilDrag = true
        setPlaybackDockCompact(false)
    }

    private func setPlaybackDockCompact(_ isCompact: Bool) {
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
            switchTab(to: tab)
            return
        }
        if isPlaybackDockCompact {
            expandPlaybackDock()
            return
        }
        path = NavigationPath()
    }

    /// Switching tabs swaps the root without a transaction animation: animating it makes the navigation bar
    /// cross-fade the large title out and back in. The dock still animates its selection on its own.
    /// Between two roots the toolbar items change a turn later, under a bar already in place (see `AppShell`).
    /// Any other switch replaces the stack's screens, which must not read as a push or pop.
    private func switchTab(to tab: PlaybackDockTab) {
        if path.isEmpty, paths[tab]?.isEmpty ?? true {
            selection = tab
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { selection = tab }
        }
    }

    /// Root screens push through the tab's path, so reselecting the tab pops them with the usual animation.
    func push(_ route: any Hashable) {
        path.append(route)
    }

    /// Swaps the screen on top of the selected tab's path for another (New Group → the group it created).
    func replaceTop(with route: any Hashable) {
        if !path.isEmpty { path.removeLast() }
        path.append(route)
    }

    /// Pops every screen pushed on the selected tab (Delete Group leaves the group's screens behind it).
    func popToRoot() {
        path = NavigationPath()
    }

    /// Opens a route on Home from outside the tabs (player, notifications). From another tab the push waits a
    /// turn: swapping the stack's root and pushing in one update left the bar showing a pushed page with nothing
    /// in it, while the stack itself stayed on Home's root.
    private func openOnHome(_ route: any Hashable) {
        playerPresentation.dismiss()
        guard selection != .home else {
            path.append(route)
            return
        }
        switchTab(to: .home)
        DispatchQueue.main.async { [self] in
            guard selection == .home else { return }
            path.append(route)
        }
    }

    func openPlayerEpisode(_ episodeID: EpisodeID, initiallyShowsNotes: Bool) {
        openOnHome(EpisodeRoute(episodeID: episodeID, initiallyShowsNotes: initiallyShowsNotes))
    }

    func openPlayerPodcast(_ feedID: FeedID) {
        openOnHome(PodcastRoute(feedID: feedID))
    }

    func openNotification(
        _ route: EpisodeNotificationRoute,
        notifications: EpisodeNotificationService,
        libraryStore: LibraryStore
    ) {
        notifications.pendingNavigation = nil
        if let episodeID = route.episodeID,
           libraryStore.episode(id: episodeID) != nil {
            openOnHome(EpisodeRoute(episodeID: episodeID, initiallyShowsNotes: false))
        } else {
            openOnHome(PodcastRoute(feedID: route.feedID))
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
        .navigationDestination(for: HistoryRoute.self) { route in
            HistoryView(filter: route.filter, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .groupRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
    }
}
