import BackgroundTasks
import SwiftUI
import PodKnotCore
import UIKit

@MainActor
private final class DownloadSessionDelegateBridge: NSObject, UIApplicationDelegate {
    static let syncTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync"
    private var downloads: DownloadService?
    private weak var sync: GPodderSyncService?
    private var backgroundEventsCompletion: (() -> Void)?
    private var backgroundSyncTask: Task<Void, Never>?

    func connect(downloads: DownloadService, sync: GPodderSyncService) {
        self.downloads = downloads
        self.sync = sync
        forwardBackgroundEventsCompletion()
    }
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.syncTaskIdentifier,
            using: nil
        ) { [weak self] task in
            guard let task = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.handleSyncRefresh(task)
            }
        }
        return true
    }

    func scheduleSyncRefresh() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.syncTaskIdentifier)
        let request = BGAppRefreshTaskRequest(identifier: Self.syncTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadService.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundEventsCompletion = completionHandler
        forwardBackgroundEventsCompletion()
    }

    private func forwardBackgroundEventsCompletion() {
        guard let downloads, let completion = backgroundEventsCompletion else {
            return
        }
        backgroundEventsCompletion = nil
        downloads.completeBackgroundEvents(completion)
    }
    private func handleSyncRefresh(_ task: BGAppRefreshTask) {
        scheduleSyncRefresh()
        guard let sync else {
            task.setTaskCompleted(success: false)
            return
        }
        backgroundSyncTask = Task { @MainActor [weak self, weak sync] in
            guard let sync else {
                task.setTaskCompleted(success: false)
                return
            }
            await sync.restore()
            await sync.syncNow()
            task.setTaskCompleted(success: !Task.isCancelled && sync.errorMessage == nil)
            self?.backgroundSyncTask = nil
        }
        task.expirationHandler = { [weak self, weak sync] in
            Task { @MainActor in
                self?.backgroundSyncTask?.cancel()
                await sync?.cancelSync()
            }
        }
    }
}
@main
struct PodKnotApp: App {
    @UIApplicationDelegateAdaptor(DownloadSessionDelegateBridge.self) private var appDelegate
    private let downloadService: DownloadService
    private let artworkStore: ArtworkStore
    private let libraryStore: LibraryStore
    private let gPodderSyncService: GPodderSyncService
    private let rssClient = RSSClient()
    private let playbackController: PlaybackController
    private let playerProxy: PlayerProxy
    private let systemAudioBridge: SystemAudioBridge
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    // swiftlint:disable:next function_body_length
    init() {
        artworkStore = ArtworkStore()

        do {
#if DEBUG
            let scenario = UITestFixtureCatalog.currentScenario
            let libraryStore: LibraryStore
            if let scenario {
                libraryStore = try UITestFixtureCatalog.makeLibraryStore(for: scenario)
                if UITestFixtureCatalog.resetsState {
                    try UITestFixtureCatalog.seed(scenario, into: libraryStore)
                }
            } else {
                libraryStore = try LibraryStore()
            }

            let fixtureEngine: ManualPlaybackEngine?
            if let scenario {
                fixtureEngine = UITestFixtureCatalog.playbackEngine(for: scenario)
            } else {
                fixtureEngine = nil
            }
            let engine: any PlaybackEngine
            if let fixtureEngine {
                engine = fixtureEngine
            } else {
                engine = AVPlayerPlaybackEngine()
            }
#else
            let libraryStore = try LibraryStore()
            let engine: any PlaybackEngine = AVPlayerPlaybackEngine()
#endif
#if DEBUG
            self.libraryStore = libraryStore
            if let scenario {
                gPodderSyncService = try UITestFixtureCatalog.makeGPodderSyncService(
                    for: scenario,
                    libraryStore: libraryStore
                )
            } else {
                gPodderSyncService = GPodderSyncService(libraryStore: libraryStore)
            }

            let downloadDirectory: URL?
            let downloadSessionConfiguration: URLSessionConfiguration?
            if let scenario {
                downloadDirectory = try UITestFixtureCatalog.downloadsDirectory(for: scenario)
                downloadSessionConfiguration = UITestFixtureCatalog.downloadSessionConfiguration(for: scenario)
            } else {
                downloadDirectory = nil
                downloadSessionConfiguration = nil
            }
#else
            self.libraryStore = libraryStore
            gPodderSyncService = GPodderSyncService(libraryStore: libraryStore)
            let downloadDirectory: URL? = nil
            let downloadSessionConfiguration: URLSessionConfiguration? = nil
#endif
            let downloadService = try DownloadService(
                library: libraryStore,
                directory: downloadDirectory,
                sessionConfiguration: downloadSessionConfiguration
            )
#if DEBUG
            if let scenario, UITestFixtureCatalog.resetsState {
                try UITestFixtureCatalog.configure(downloadService, for: scenario, store: libraryStore)
            } else {
                downloadService.restore()
            }
#else
            downloadService.restore()
#endif
            self.downloadService = downloadService

            let controller = PlaybackController(library: libraryStore, downloads: downloadService, engine: engine)
            playbackController = controller
            playerProxy = PlayerProxy(controller: controller, artworkStore: artworkStore)
            systemAudioBridge = SystemAudioBridge(controller: controller, artworkStore: artworkStore)
            appDelegate.connect(downloads: downloadService, sync: gPodderSyncService)
#if DEBUG
            if let scenario, let fixtureEngine {
                UITestFixtureCatalog.configure(fixtureEngine, for: scenario)
            }
#endif
        } catch {
            fatalError("Unable to open the local library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--podknot-episode-row-catalog") {
                    EpisodeRowStateCatalogView()
                } else {
                    AppShell()
                }
#else
                AppShell()
#endif
            }
                .environment(libraryStore)
                .environment(artworkStore)
                .environment(playerProxy)
                .environment(downloadService)
                .environment(gPodderSyncService)
                .task {
#if DEBUG
                    guard !UITestFixtureCatalog.usesConnectedGPodderFixture else { return }
#endif
                    appDelegate.scheduleSyncRefresh()
                    await gPodderSyncService.restore()
                    await gPodderSyncService.syncNow()
                    await libraryStore.refreshFollowedPodcasts { url in
                        switch try await rssClient.fetch(url: url) {
                        case .modified(let podcast, _):
                            return podcast
                        case .notModified, .failure:
                            return nil
                        }
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
#if DEBUG
                        guard !UITestFixtureCatalog.usesConnectedGPodderFixture else { return }
#endif
                        Task {
                            await gPodderSyncService.syncNow()
                        }
                    } else if phase == .inactive || phase == .background {
                        appDelegate.scheduleSyncRefresh()
                        playbackController.saveForBackground()
                    }
                }
        }
    }
}
