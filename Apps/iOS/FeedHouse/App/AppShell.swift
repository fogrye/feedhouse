import FeedHouseCore
import SwiftUI

struct AppShell: View {
    @Environment(PlayerProxy.self) private var player
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(UpNextPlanner.self) private var upNextPlanner
    @Environment(ArtworkStore.self) private var artworkStore
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeNotificationService.self) private var notifications
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(PodcastSpeeds.self) private var podcastSpeeds
    @State private var viewModel = AppShellViewModel()
    @State private var playerMorph = PlayerMorphCoordinator()
    @State private var libraryViewModel = LibraryViewModel()
    @State private var queueViewModel = QueueViewModel()
    /// The tab whose root toolbar shows. It follows `selection` one update later: replacing the root and its items
    /// in one update swaps the bar instantly, while changing items under a root already in place morphs the glass.
    @State private var toolbarTab = PlaybackDockTab.home

    var body: some View {
        // The viewport follows the dock; scroll views only collapse it when the shorter margin still scrolls.
        let hasPlayer = player.prepared != nil
        let isCompact = viewModel.isPlaybackDockCompact
        let isDockHidden = viewModel.isPlaybackDockHidden
        let reservedDockHeight = PlaybackDock.contentHeight(isCompact: isCompact, hasPlayer: hasPlayer)
        let collapseReduction = isCompact ? 0
            : reservedDockHeight - PlaybackDock.contentHeight(isCompact: true, hasPlayer: hasPlayer)

        ZStack {
            NavigationStack(path: $viewModel.path) {
                tabRoot
                    .toolbar {
                        if toolbarTab == .library {
                            LibraryToolbar(viewModel: libraryViewModel)
                        } else if toolbarTab == .upNext {
                            QueueToolbar(viewModel: queueViewModel)
                        }
                    }
                    .onChange(of: viewModel.selection) { old, tab in
                        // Leaving a tab drops its transient state, as it did when each tab rebuilt its own screen.
                        if old == .upNext { queueViewModel.leave() }
                        if old == .library {
                            libraryViewModel.searchText = ""
                            libraryViewModel.filter = .all
                        }
                        // A turn later than the root swap: Library's search bar leaves the bar in that update,
                        // and an item change in the same update would snap instead of morphing. Only the items
                        // animate; the root swap itself doesn't, or the large title fades out and back.
                        DispatchQueue.main.async {
                            withAnimation(.smooth) { toolbarTab = tab }
                        }
                    }
            }
            .contentMargins(.bottom, reservedDockHeight, for: .scrollContent)
            .contentMargins(.bottom, reservedDockHeight, for: .scrollIndicators)
            .environment(\.playbackDockCollapseReduction, collapseReduction)
            .environment(\.playbackDockHeight, isDockHidden ? 0 : reservedDockHeight)
            .environment(\.setPlaybackDockHidden, SetPlaybackDockHiddenAction(viewModel: viewModel))
            .environment(\.selectPlaybackDockTab, SelectPlaybackDockTabAction(viewModel: viewModel))
            .environment(\.pushNavigationRoute, PushNavigationRouteAction(viewModel: viewModel))
        }
        .overlay(alignment: .bottom) {
            // Under the dock, which draws next. The player carries its own toast while it's on screen.
            if viewModel.playerPresentation.renderSnapshot == nil {
                PodcastSpeedNoticeToast(edge: .bottom)
                    .padding(.bottom, isDockHidden ? 8 : reservedDockHeight + 12)
            }
        }
        .overlay(alignment: .bottom) {
            PlaybackDock(
                player: player,
                selection: Binding(get: { viewModel.selection }, set: viewModel.selectDockTab),
                isCompact: viewModel.isPlaybackDockCompact,
                onExpand: { viewModel.expandPlaybackDock() },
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
                    .environment(groupLibrary)
                    .environment(upNextPlanner)
                    .environment(artworkStore)
                    .environment(episodeActions)
                    .environment(playerMorph)
                    .environment(podcastSpeeds)
                    .tint(AppTheme.glyphAccent)
                }
            }
        }
        .onChange(of: player.prepared?.identity) { _, identity in
            if identity == nil {
                viewModel.playerPresentation.dismiss()
                viewModel.expandPlaybackDock()
            }
        }
        .tint(AppTheme.primary)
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

    /// The selected tab's root. Every tab shares the one NavigationStack, so its bar persists across tabs and
    /// the glass toolbar morphs between their items, as it does on a push.
    @ViewBuilder
    private var tabRoot: some View {
        switch viewModel.selection {
        case .home:
            HomeView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        case .library:
            LibraryView(viewModel: libraryViewModel, onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        case .upNext:
            QueueView(viewModel: queueViewModel, onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        case .settings:
            SettingsView(onPlaybackDockScroll: { updatePlaybackDock(for: $0) })
        }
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
