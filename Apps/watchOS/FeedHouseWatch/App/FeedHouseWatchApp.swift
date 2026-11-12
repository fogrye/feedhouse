import SwiftUI
import WatchKit

@main
struct FeedHouseWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApplicationDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    private var model: WatchAppModel { delegate.model }

    var body: some Scene {
        WindowGroup {
            Group {
                if let runtime = model.runtime, let companion = model.companion {
                    WatchRootView(runtime: runtime, companion: companion)
                } else if let error = model.error {
                    ScrollView {
                        VStack(spacing: 12) {
                            WatchStateMessage(title: "Library unavailable", message: error, symbol: "exclamationmark.triangle.fill")
                            Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.load() } }
                                .buttonStyle(.watchPrimary)
                        }
                    }
                } else {
                    ProgressView("Opening library…")
                }
            }
            .tint(WatchStyle.accent)
            .task { await model.load() }
            .onChange(of: scenePhase) { _, phase in
                Task {
                    if phase == .active {
                        model.companion?.activate()
                        model.runtime?.activate()
                    } else if phase == .background {
                        await model.runtime?.background()
                    }
                }
            }
        }
    }
}

private struct WatchRootView: View {
    let runtime: WatchRuntime
    let companion: WatchCompanion
    @State private var navigation = WatchNavigation()
    @State private var handingOff = false
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped as the player closes so the browsing stack appears again and takes the Crown back (see below).
    @State private var browsingGeneration = 0

    private var playback: WatchPlaybackProxy { companion.playback }

    var body: some View {
        // watchOS covers blur in rather than slide, so the player is a layer that moves up from the bottom edge
        // over Home, with its own stack for what opens from it.
        ZStack {
            NavigationStack(path: $navigation.path) {
                WatchHomeView(runtime: runtime, playback: playback)
                    .navigationDestination(for: WatchRoute.self) { destination($0) }
            }
            .id(browsingGeneration)
            .allowsHitTesting(!navigation.isPlayerPresented)
            .accessibilityHidden(navigation.isPlayerPresented)
            if navigation.isPlayerPresented {
                NavigationStack(path: $navigation.playerPath) {
                    WatchPlayerView.Screen(runtime: runtime, companion: companion)
                        .navigationDestination(for: WatchRoute.self) { destination($0) }
                }
                .background(Color.black.ignoresSafeArea())
                .transition(.move(edge: .bottom))
                .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: navigation.isPlayerPresented)
        // The player's Watch volume control takes the Crown while the player is up, and letting it go hands it to
        // nobody: a closed layer isn't a navigation pop, so the screen underneath never reclaims it and the Crown
        // stays dead until a touch. A fresh browsing stack appears and does; its path survives, scroll positions don't.
        .onChange(of: navigation.isPlayerPresented) { _, presented in
            if !presented { browsingGeneration += 1 }
        }
        .environment(navigation)
        #if DEBUG
        .task { WatchFixtures.applyInitialRoute(runtime, to: navigation) }
        #endif
        .alert("Unable to complete action", isPresented: Binding(
            get: { navigation.error != nil || runtime.player.error != nil },
            set: { if !$0 { navigation.error = nil; runtime.player.clearError() } }
        )) {
            Button("OK") { navigation.error = nil; runtime.player.clearError() }
        } message: {
            Text(navigation.error ?? runtime.player.error ?? "Try again.")
        }
        .onChange(of: runtime.player.issue) { _, issue in
            if issue != nil && navigation.topRoute != .playbackIssue { navigation.push(.playbackIssue) }
        }
        .onChange(of: playback.isReachable, initial: true) { _, _ in handoffIfNeeded() }
        .onChange(of: playback.watchPlayingEpisode) { _, _ in handoffIfNeeded() }
        .task { await showPlayerIfPlaying() }
        .onChange(of: scenePhase) { previous, phase in
            if phase == .active, previous == .background { Task { await showPlayerIfPlaying() } }
        }
    }

    /// Opened while something plays, on either device: the player is what the listener came for. Only a launch
    /// or a return from the background counts, not a wrist raise, which only wakes the app. The iPhone's state
    /// arrives a moment after the app opens, so this watches for 2 s, and gives up once the listener navigates.
    private func showPlayerIfPlaying() async {
        let path = navigation.path
        let wasPresented = navigation.isPlayerPresented
        let playerPath = navigation.playerPath
        for _ in 0..<10 {
            guard navigation.path == path, navigation.isPlayerPresented == wasPresented,
                  navigation.playerPath == playerPath,
                  !navigation.isPlayerFrontmost, navigation.topRoute != .playbackIssue else { return }
            if playback.state.isPlayingOrStarting {
                navigation.showPlayer()
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    @ViewBuilder
    private func destination(_ route: WatchRoute) -> some View {
        switch route {
        case .library: WatchLibraryView(runtime: runtime, companion: companion)
        case .list(let list): WatchEpisodeListView(list: list, runtime: runtime)
        case .podcast(let feedID): WatchPodcastView(feedID: feedID, runtime: runtime, companion: companion)
        case .episode(let id): WatchEpisodeView(episodeID: id, runtime: runtime, playback: playback)
        case .downloads: WatchDownloadsView(runtime: runtime)
        case .speed: WatchSpeedPickerView(playback: playback)
        case .upNext: WatchUpNextView(playback: playback)
        case .playbackIssue: WatchPlaybackIssueView(runtime: runtime)
        }
    }

    private func handoffIfNeeded() {
        guard !handingOff, playback.isReachable, playback.watchPlayingEpisode != nil else { return }
        handingOff = true
        Task {
            defer { handingOff = false }
            // Require stable reachability so a flapping link never hands off.
            try? await Task.sleep(for: .seconds(3))
            guard playback.isReachable, let id = playback.watchPlayingEpisode, playback.phoneCanTakeOver else { return }
            // The Watch pauses only after the iPhone confirms.
            await playback.handOff(id)
        }
    }
}
