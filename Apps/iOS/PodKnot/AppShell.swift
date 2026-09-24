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
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue

    @State private var selection = PlaybackDockTab.library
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
        let dockHeight = PlaybackDock.contentHeight(
            isCompact: isPlaybackDockCompact,
            hasPlayer: player.prepared != nil
        )

        ZStack {
            selectedTabContent
                .contentMargins(.bottom, dockHeight, for: .scrollContent)
                .contentMargins(.bottom, dockHeight, for: .scrollIndicators)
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
                if let snapshot = playerPresentation.renderSnapshot {
                    NowPlayingView(
                        player: player,
                        presentedIdentity: snapshot.identity,
                        onMinimize: { playerPresentation.dismiss() },
                        onOpenEpisode: openPlayerEpisode,
                        onOpenPodcast: openPlayerPodcast
                    )
                    .environment(player)
                    .environment(libraryStore)
                    .environment(artworkStore)
                    .tint(AppTheme.petrol.primary)
                    .environment(\.colorScheme, .light)
                }
            }
        }
        .onChange(of: player.prepared?.identity) { _, identity in
            playerPresentation.invalidate(for: identity)
            if identity == nil {
                setPlaybackDockCompact(false)
            }
        }
        .tint(theme.primary)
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
}
