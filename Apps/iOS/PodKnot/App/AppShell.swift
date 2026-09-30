import PodKnotCore
import SwiftUI

struct AppShell: View {
    @Environment(PlayerProxy.self) private var player
    @Environment(ArtworkStore.self) private var artworkStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeNotificationService.self) private var notifications
    @Environment(EpisodeActions.self) private var episodeActions
    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    @State private var viewModel = AppShellViewModel()
    @State private var playerMorph = PlayerMorphCoordinator()
    @State private var isDockHidden = false

    var body: some View {
        // The viewport follows the dock; scroll views only collapse it when the shorter margin still scrolls.
        let hasPlayer = player.prepared != nil
        let isCompact = viewModel.isPlaybackDockCompact
        let reservedDockHeight = PlaybackDock.contentHeight(isCompact: isCompact, hasPlayer: hasPlayer)
        let collapseReduction = isCompact ? 0
            : reservedDockHeight - PlaybackDock.contentHeight(isCompact: true, hasPlayer: hasPlayer)

        ZStack {
            selectedTabContent
                .contentMargins(.bottom, reservedDockHeight, for: .scrollContent)
                .contentMargins(.bottom, reservedDockHeight, for: .scrollIndicators)
                .environment(\.playbackDockCollapseReduction, collapseReduction)
                .environment(\.playbackDockHeight, isDockHidden ? 0 : reservedDockHeight)
                .environment(\.setPlaybackDockHidden) { hidden in
                    withAnimation(.easeInOut(duration: 0.25)) { isDockHidden = hidden }
                }
                .environment(\.selectPlaybackDockTab) { viewModel.selectDockTab($0) }
        }
        .overlay(alignment: .bottom) {
            PlaybackDock(
                player: player,
                theme: theme,
                selection: Binding(get: { viewModel.selection }, set: viewModel.selectDockTab),
                isCompact: viewModel.isPlaybackDockCompact,
                onExpand: { viewModel.setPlaybackDockCompact(false) },
                onOpen: { snapshot in viewModel.playerPresentation.present(snapshot) }
            )
            .offset(y: isDockHidden ? 240 : 12)
            .allowsHitTesting(!isDockHidden)
            .accessibilityHidden(isDockHidden)
            // The keyboard slides over the dock instead of pushing it up.
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .background {
            UIKitPlayerPresenter(
                isPresented: viewModel.playerPresentation.isPresented,
                presentation: viewModel.playerPresentation,
                morph: playerMorph
            ) {
                if viewModel.playerPresentation.renderSnapshot != nil {
                    NowPlayingView(
                        player: player,
                        onMinimize: { viewModel.playerPresentation.dismiss() },
                        onOpenEpisode: viewModel.openPlayerEpisode,
                        onOpenPodcast: viewModel.openPlayerPodcast
                    )
                    .environment(player)
                    .environment(libraryStore)
                    .environment(artworkStore)
                    .environment(episodeActions)
                    .environment(playerMorph)
                    .tint(theme.primary)
                    .environment(\.colorScheme, .light)
                }
            }
        }
        .onChange(of: player.prepared?.identity) { _, identity in
            if identity == nil {
                viewModel.playerPresentation.dismiss()
                viewModel.setPlaybackDockCompact(false)
            }
        }
        .tint(theme.primary)
        .environment(playerMorph)
        .onChange(of: notifications.pendingNavigation) { _, route in
            if let route { viewModel.openNotification(route, notifications: notifications, libraryStore: libraryStore) }
        }
        .task {
            if let route = notifications.pendingNavigation {
                viewModel.openNotification(route, notifications: notifications, libraryStore: libraryStore)
            }
        }
    }

    private var theme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }

    @ViewBuilder
    private var selectedTabContent: some View {
        switch viewModel.selection {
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
        NavigationStack(path: $viewModel.homePath) {
            HomeView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
                .navigationDestination(for: AppShellViewModel.EpisodeRoute.self) { route in
                    EpisodeDetailView(
                        episodeID: route.episodeID,
                        initiallyShowsNotes: route.initiallyShowsNotes,
                        onPlaybackDockScroll: { updatePlaybackDock(for: $0) }
                    )
                }
                .navigationDestination(for: AppShellViewModel.PodcastRoute.self) { route in
                    PodcastDetailView(
                        feedID: route.feedID,
                        onPlaybackDockScroll: { updatePlaybackDock(for: $0) }
                    )
                }
        }
    }

    private var libraryTab: some View {
        NavigationStack(path: $viewModel.libraryPath) {
            LibraryView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
    }

    private var upNextTab: some View {
        NavigationStack(path: $viewModel.upNextPath) {
            QueueView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
        .id(viewModel.upNextStackReset)
    }

    private var settingsTab: some View {
        NavigationStack(path: $viewModel.settingsPath) {
            SettingsView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
        .id(viewModel.settingsStackReset)
    }

    private func updatePlaybackDock(for direction: PlaybackDockScrollDirection) {
        viewModel.updatePlaybackDock(for: direction, hasPlayer: player.prepared != nil)
    }
}

#if DEBUG
#Preview("App · Library and player") {
    PreviewHost { _ in
        AppShell()
    }
}

#Preview("App · Empty library") {
    PreviewHost(.empty) { _ in
        AppShell()
    }
}
#endif
