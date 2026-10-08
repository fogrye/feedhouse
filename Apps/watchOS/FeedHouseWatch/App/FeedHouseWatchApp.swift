import SwiftUI
import WatchKit

@main
struct FeedHouseWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchApplicationDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = WatchAppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if let runtime = model.runtime, let companion = model.companion {
                    WatchRootView(runtime: runtime, companion: companion)
                } else if let error = model.error {
                    ScrollView {
                        VStack(spacing: 12) {
                            WatchStateMessage(title: "Library unavailable", message: error, symbol: "exclamationmark.triangle.fill")
                            Button("Try Again", systemImage: "arrow.clockwise") { Task { await model.load(delegate: delegate) } }
                                .buttonStyle(.watchPrimary)
                        }
                    }
                } else {
                    ProgressView("Opening library…")
                }
            }
            .tint(WatchStyle.accent)
            .task { await model.load(delegate: delegate) }
            .onChange(of: scenePhase) { _, phase in
                Task {
                    if phase == .active {
                        await model.runtime?.activate()
                        model.companion?.activate()
                    } else if phase == .background {
                        await model.runtime?.background()
                    }
                }
            }
        }
    }
}

@MainActor
@Observable
private final class WatchAppModel {
    private(set) var runtime: WatchRuntime?
    private(set) var companion: WatchCompanion?
    private(set) var error: String?
    private var isLoading = false

    func load(delegate: WatchApplicationDelegate) async {
        guard runtime == nil, !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let runtime = try await WatchRuntime.load()
            let companion = WatchCompanion(library: runtime.library, player: runtime.player)
            self.runtime = runtime
            self.companion = companion
            delegate.connect(runtime)
            companion.start()
        } catch {
            self.error = error.localizedDescription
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
                    case .library: WatchLibraryView(runtime: runtime)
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
              let id = runtime.player.episodeID else { return }
        handingOff = true
        Task {
            defer { handingOff = false }
            await runtime.player.pause()
            guard companion.session.isReachable,
                  companion.session.remote != nil,
                  companion.session.remote?.isPlaying != true else { return }
            await companion.session.takeOverIfIdle(id, at: runtime.player.position)
            if let error = companion.session.commandError { navigation.error = error }
        }
    }
}
