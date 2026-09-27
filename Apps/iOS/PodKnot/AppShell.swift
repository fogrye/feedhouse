import PodKnotCore
import SwiftUI

struct AppShell: View {

    private struct PlayerEpisodeRoute: Hashable {
        let episodeID: EpisodeID
        let initiallyShowsNotes: Bool
    }

    private struct PlayerPodcastRoute: Hashable {
        let feedID: FeedID
    }

    @Environment(PlayerProxy.self) private var player
    @Environment(ArtworkStore.self) private var artworkStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeNotificationService.self) private var notifications
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue

    @State private var selection = PlaybackDockTab.home
    @State private var homePath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var upNextPath = NavigationPath()
    @State private var settingsPath = NavigationPath()
    // Closure-based NavigationLinks do not populate NavigationPath; rebuild their stacks on reselection.
    @State private var upNextStackReset = 0
    @State private var settingsStackReset = 0
    @State private var playerPresentation = PlayerMorphPresentationState()
    @State private var isPlaybackDockCompact = false
    var body: some View {
        // Keep the scroll viewport stable while the overlaid dock animates between sizes.
        let reservedDockHeight = PlaybackDock.contentHeight(
            isCompact: false,
            hasPlayer: player.prepared != nil
        )

        ZStack {
            selectedTabContent
                .contentMargins(.bottom, reservedDockHeight, for: .scrollContent)
                .contentMargins(.bottom, reservedDockHeight, for: .scrollIndicators)
        }
        .overlay(alignment: .bottom) {
            PlaybackDock(
                player: player,
                theme: theme,
                selection: Binding(get: { selection }, set: selectDockTab),
                isCompact: isPlaybackDockCompact,
                onExpand: { setPlaybackDockCompact(false) },
                onOpen: { snapshot in playerPresentation.present(snapshot) }
            )
            .offset(y: 12)
        }
        .background {
            UIKitPlayerPresenter(
                isPresented: playerPresentation.isPresented,
                presentation: playerPresentation
            ) {
                if playerPresentation.renderSnapshot != nil {
                    NowPlayingView(
                        player: player,
                        onMinimize: { playerPresentation.dismiss() },
                        onOpenEpisode: openPlayerEpisode,
                        onOpenPodcast: openPlayerPodcast
                    )
                    .environment(player)
                    .environment(libraryStore)
                    .environment(artworkStore)
                    .tint(theme.primary)
                    .environment(\.colorScheme, .light)
                }
            }
        }
        .onChange(of: player.prepared?.identity) { _, identity in
            if identity == nil {
                playerPresentation.dismiss()
                setPlaybackDockCompact(false)
            }
        }
        .tint(theme.primary)
        .onChange(of: notifications.pendingNavigation) { _, route in
            if let route { openNotification(route) }
        }
        .task {
            if let route = notifications.pendingNavigation { openNotification(route) }
        }
    }

    private var theme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }

    @ViewBuilder
    private var selectedTabContent: some View {
        switch selection {
        case .home:
            homeTab
        case .library:
            libraryTab
        case .upNext:
            upNextTab
        case .settings:
            settingsTab
        }
    }

    private var homeTab: some View {
        NavigationStack(path: $homePath) {
            HomeView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
                .navigationDestination(for: PlayerEpisodeRoute.self) { route in
                    EpisodeDetailView(
                        episodeID: route.episodeID,
                        initiallyShowsNotes: route.initiallyShowsNotes,
                        onPlaybackDockScroll: { updatePlaybackDock(for: $0) }
                    )
                }
                .navigationDestination(for: PlayerPodcastRoute.self) { route in
                    PodcastDetailView(
                        feedID: route.feedID,
                        onPlaybackDockScroll: { updatePlaybackDock(for: $0) }
                    )
                }
        }
    }

    private var libraryTab: some View {
        NavigationStack(path: $libraryPath) {
            LibraryView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
    }

    private var upNextTab: some View {
        NavigationStack(path: $upNextPath) {
            QueueView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
        .id(upNextStackReset)
    }

    private var settingsTab: some View {
        NavigationStack(path: $settingsPath) {
            SettingsView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
        .id(settingsStackReset)
    }

    private func updatePlaybackDock(for direction: PlaybackDockScrollDirection) {
        switch direction {
        case .downward:
            guard player.prepared != nil else { return }
            setPlaybackDockCompact(true)
        case .top:
            setPlaybackDockCompact(false)
        }
    }

    private func setPlaybackDockCompact(_ isCompact: Bool) {
        guard isPlaybackDockCompact != isCompact else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            isPlaybackDockCompact = isCompact
        }
    }

    private func selectDockTab(_ tab: PlaybackDockTab) {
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

    private func openPlayerEpisode(_ episodeID: EpisodeID, initiallyShowsNotes: Bool) {
        playerPresentation.dismiss()
        selection = .home
        homePath.append(
            PlayerEpisodeRoute(episodeID: episodeID, initiallyShowsNotes: initiallyShowsNotes)
        )
    }

    private func openPlayerPodcast(_ feedID: FeedID) {
        playerPresentation.dismiss()
        selection = .home
        homePath.append(PlayerPodcastRoute(feedID: feedID))
    }

    private func openNotification(_ route: EpisodeNotificationRoute) {
        notifications.pendingNavigation = nil
        playerPresentation.dismiss()
        selection = .home
        if let episodeID = route.episodeID,
           libraryStore.snapshot.episodes.contains(where: { $0.id == episodeID }) {
            homePath.append(PlayerEpisodeRoute(episodeID: episodeID, initiallyShowsNotes: false))
        } else if libraryStore.snapshot.podcasts.contains(where: { $0.feedID == route.feedID }) {
            homePath.append(PlayerPodcastRoute(feedID: route.feedID))
        } else {
            homePath.append(PlayerPodcastRoute(feedID: route.feedID))
        }
    }
}
