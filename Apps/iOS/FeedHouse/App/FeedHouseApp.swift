import SwiftUI
import UIKit

@MainActor
@main
struct FeedHouseApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadTask: Task<AppRuntime, Error>
    @State private var loadID = UUID()
    @State private var phase: RuntimePhase = .loading
    @State private var didStartRuntime = false
    private let runtimeLoader: AppRuntimeLoader

    init() {
        let loader = AppRuntimeLoader()
        runtimeLoader = loader
        _loadTask = State(initialValue: loader.start())
        appDelegate.setRuntimeLoader { loader.start() }
        OvernightTranscription.register { loader.start() }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch phase {
                case .loading:
                    ProgressView("Loading Library")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let error):
                    VStack(spacing: 12) {
                        ContentUnavailableView(
                            "Unable to Open Library",
                            systemImage: "externaldrive.badge.exclamationmark",
                            description: Text(error.localizedDescription)
                        )
                        Button("Retry", action: retry)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .ready(let runtime):
                    readyRoot(runtime)
                }
            }
            .task(id: loadID) {
                do {
                    phase = .ready(try await loadTask.value)
                } catch {
                    phase = .failed(error)
                }
            }
        }
    }

    @ViewBuilder
    private func readyRoot(_ runtime: AppRuntime) -> some View {
        ZStack {
#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--feedhouse-episode-row-catalog") {
                EpisodeRowStateCatalogView()
            } else {
                AppShell()
            }
#else
            AppShell()
#endif
        }
        .environment(runtime.libraryStore)
        .environment(runtime.artworkStore)
        .environment(runtime.playerProxy)
        .environment(runtime.groupLibrary)
        .environment(runtime.upNextPlanner)
        .environment(runtime.playbackController.listeningStatistics)
        .environment(runtime.downloadService)
        .environment(runtime.mediaCache)
        .environment(runtime.gPodderSyncService)
        .environment(runtime.feedRefreshService)
        .environment(runtime.notificationService)
        .environment(runtime.studioDirectory)
        .environment(runtime.discoverDirectory)
        .environment(runtime.episodeActions)
        .environment(runtime.discoveryClients)
        .environment(runtime.backupService)
        .environment(runtime.transcriptService)
        .environment(runtime.podcastSpeeds)
        .task {
            appDelegate.connect(runtime)
            guard !didStartRuntime else { return }
            didStartRuntime = true
            runtime.maintenance.sceneChanged(active: scenePhase != .background)
            runtime.maintenance.audioChanged(active: runtime.playerProxy.playback.state == .playing
                || runtime.playerProxy.playback.state == .buffering)
            await runtime.start(appDelegate: appDelegate)
            OvernightTranscription.schedule(runtime)
            if scenePhase == .active { runtime.maintenance.foregroundEntered() }
        }
        .onChange(of: scenePhase) {
            let phase = scenePhase
            // The checkpoint grant must exist before the scene change suspends execution.
            if phase == .inactive { runtime.playbackController.listeningStatistics.flush() }
            if phase == .background {
                appDelegate.saveAndSyncPlaybackForBackground(UIApplication.shared)
                OvernightTranscription.schedule(runtime)
            }
            runtime.maintenance.scenePhaseChanged(phase)
            if phase == .active {
                runtime.podcastSpeeds.sceneBecameActive()
                // A "past week" window may have moved on while the app was away; Up Next's sources and order catch up.
                runtime.upNextPlanner.reconcile()
                runtime.upNextPlanner.refresh()
                Task { await runtime.notificationService.deliverPending() }
            }
        }
        .onChange(of: runtime.playerProxy.playback.state) { _, state in
            runtime.maintenance.audioChanged(active: state == .playing || state == .buffering)
        }
        .onChange(of: runtime.gPodderSyncService.isConfigured) {
            runtime.maintenance.accountChanged()
        }
    }

    private func retry() {
        loadTask = runtimeLoader.replace()
        phase = .loading
        loadID = UUID()
    }
}

@MainActor
private enum RuntimePhase {
    case loading
    case failed(Error)
    case ready(AppRuntime)
}
