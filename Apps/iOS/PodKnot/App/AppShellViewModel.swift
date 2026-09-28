import Observation
import PodKnotCore
import SwiftUI

@MainActor
@Observable
final class AppShellViewModel {
    struct EpisodeRoute: Hashable {
        let episodeID: EpisodeID
        let initiallyShowsNotes: Bool
    }

    struct PodcastRoute: Hashable {
        let feedID: FeedID
    }

    var selection = PlaybackDockTab.home
    var homePath = NavigationPath()
    var libraryPath = NavigationPath()
    var upNextPath = NavigationPath()
    var settingsPath = NavigationPath()
    // Closure-based NavigationLinks do not populate NavigationPath; rebuild their stacks on reselection.
    var upNextStackReset = 0
    var settingsStackReset = 0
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
        case .upNext:
            upNextPath = NavigationPath()
            upNextStackReset += 1
        case .settings:
            settingsPath = NavigationPath()
            settingsStackReset += 1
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
