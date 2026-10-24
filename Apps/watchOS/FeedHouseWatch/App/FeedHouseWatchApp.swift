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

    var body: some View {
        NavigationStack(path: $navigation.path) {
            WatchHomeView(runtime: runtime, companion: companion)
                .navigationDestination(for: WatchRoute.self) { route in
                    switch route {
                    case .library: WatchLibraryView(runtime: runtime, companion: companion)
                    case .list(let list): WatchEpisodeListView(list: list, runtime: runtime)
                    case .podcast(let feedID): WatchPodcastView(feedID: feedID, runtime: runtime, companion: companion)
                    case .episode(let id): WatchEpisodeView(episodeID: id, runtime: runtime, companion: companion)
                    case .downloads: WatchDownloadsView(runtime: runtime)
                    case .player: WatchPlayerView(runtime: runtime, companion: companion)
                    case .options: WatchPlaybackOptionsView(runtime: runtime, companion: companion)
                    case .speed: WatchSpeedPickerView(runtime: runtime, companion: companion)
                    case .upNext: WatchUpNextView(runtime: runtime, companion: companion)
                    case .playbackIssue: WatchPlaybackIssueView(runtime: runtime)
                    }
                }
        }
        .environment(navigation)
        #if DEBUG
        .task { if let path = WatchFixtures.initialPath(runtime) { navigation.path = path } }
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
            if issue != nil && navigation.path.last != .playbackIssue { navigation.path.append(.playbackIssue) }
        }
        .onChange(of: companion.session.isReachable, initial: true) { _, _ in handoffIfNeeded() }
        .onChange(of: runtime.player.isPlaying) { _, _ in handoffIfNeeded() }
    }

    private func handoffIfNeeded() {
        guard !handingOff, companion.session.isReachable, runtime.player.isPlaying,
              runtime.player.episodeID != nil else { return }
        handingOff = true
        Task {
            defer { handingOff = false }
            // Require stable reachability so a flapping link never hands off.
            try? await Task.sleep(for: .seconds(3))
            guard companion.session.isReachable, runtime.player.isPlaying,
                  let id = runtime.player.episodeID,
                  companion.session.remote != nil,
                  companion.session.remote?.isPlaying != true else { return }
            // The Watch keeps playing until the iPhone accepts; it replies while still loading, so a reply that
            // names this episode or reports playing is enough to stop the Watch.
            guard await companion.session.takeOverIfIdle(id, at: runtime.player.position) else { return }
            if companion.session.remote?.episodeID == id || companion.session.remote?.isPlaying == true {
                await runtime.player.pause()
            }
        }
    }
}
