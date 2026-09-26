import BackgroundTasks
import SwiftUI
import PodKnotCore
import UIKit

@MainActor
private final class AppRuntime {
    let downloadService: DownloadService
    let artworkStore: ArtworkStore
    let libraryStore: LibraryStore
    let gPodderSyncService: GPodderSyncService
    let playbackController: PlaybackController
    let playerProxy: PlayerProxy
    let systemAudioBridge: SystemAudioBridge
    let rssClient: RSSClient
    private let usesConnectedGPodderFixture: Bool

    private init(
        downloadService: DownloadService,
        artworkStore: ArtworkStore,
        libraryStore: LibraryStore,
        gPodderSyncService: GPodderSyncService,
        playbackController: PlaybackController,
        playerProxy: PlayerProxy,
        systemAudioBridge: SystemAudioBridge,
        rssClient: RSSClient,
        usesConnectedGPodderFixture: Bool
    ) {
        self.downloadService = downloadService
        self.artworkStore = artworkStore
        self.libraryStore = libraryStore
        self.gPodderSyncService = gPodderSyncService
        self.playbackController = playbackController
        self.playerProxy = playerProxy
        self.systemAudioBridge = systemAudioBridge
        self.rssClient = rssClient
        self.usesConnectedGPodderFixture = usesConnectedGPodderFixture
    }

    static func load() async throws -> AppRuntime {
        let artworkStore = ArtworkStore()

#if DEBUG
        let scenario = UITestFixtureCatalog.currentScenario
        let libraryStore: LibraryStore
        if let scenario {
            libraryStore = try await UITestFixtureCatalog.makeLibraryStore(for: scenario)
            if UITestFixtureCatalog.resetsState {
                try await UITestFixtureCatalog.seed(scenario, into: libraryStore)
            }
        } else {
            libraryStore = try await LibraryStore.open()
        }

        let fixtureEngine = scenario.map { UITestFixtureCatalog.playbackEngine(for: $0) }
        let engine: any PlaybackEngine = fixtureEngine ?? AVPlayerPlaybackEngine()
        let syncService: GPodderSyncService
        if let scenario {
            syncService = try UITestFixtureCatalog.makeGPodderSyncService(
                for: scenario,
                libraryStore: libraryStore
            )
        } else {
            syncService = GPodderSyncService(libraryStore: libraryStore)
        }

        let downloadDirectory = try scenario.map { try UITestFixtureCatalog.downloadsDirectory(for: $0) }
        let downloadSessionConfiguration = scenario.map {
            UITestFixtureCatalog.downloadSessionConfiguration(for: $0)
        }
#else

        let libraryStore = try await LibraryStore.open()
        let engine: any PlaybackEngine = AVPlayerPlaybackEngine()
        let syncService = GPodderSyncService(libraryStore: libraryStore)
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
            try await UITestFixtureCatalog.configure(downloadService, for: scenario, store: libraryStore)
        } else {
            downloadService.restore()
        }
#else
        downloadService.restore()
#endif
        let playbackController = PlaybackController(
            library: libraryStore,
            downloads: downloadService,
            engine: engine
        )
        let playerProxy = PlayerProxy(controller: playbackController, artworkStore: artworkStore)
        let systemAudioBridge = SystemAudioBridge(controller: playbackController, artworkStore: artworkStore)
#if DEBUG
        if let scenario, let fixtureEngine {
            UITestFixtureCatalog.configure(fixtureEngine, for: scenario)
        }
        let usesConnectedGPodderFixture = UITestFixtureCatalog.usesConnectedGPodderFixture
#else
        let usesConnectedGPodderFixture = false
#endif
        return AppRuntime(
            downloadService: downloadService,
            artworkStore: artworkStore,
            libraryStore: libraryStore,
            gPodderSyncService: syncService,
            playbackController: playbackController,
            playerProxy: playerProxy,
            systemAudioBridge: systemAudioBridge,
            rssClient: RSSClient(),
            usesConnectedGPodderFixture: usesConnectedGPodderFixture
        )
    }

    func start(appDelegate: DownloadSessionDelegateBridge) async {
        await artworkStore.maintain()
        guard !usesConnectedGPodderFixture else { return }
        appDelegate.scheduleSyncRefresh()
        await gPodderSyncService.restore()
        await gPodderSyncService.syncStartup()
        if !gPodderSyncService.isConnected {
            await libraryStore.refreshFollowedPodcasts { url in
                switch try await rssClient.fetch(url: url) {
                case .modified(let podcast, _):
                    return podcast
                case .notModified, .failure:
                    return nil
                }
            }
        }
    }
}

@MainActor
private enum AppRuntimeLoader {
    private static var task: Task<AppRuntime, Error>?

    static func start() -> Task<AppRuntime, Error> {
        if let task { return task }
        let task = Task { try await AppRuntime.load() }
        self.task = task
        return task
    }

    static func replace() -> Task<AppRuntime, Error> {
        let task = Task { try await AppRuntime.load() }
        self.task = task
        return task
    }
}

@MainActor
private final class DownloadSessionDelegateBridge: NSObject, UIApplicationDelegate {
    typealias RuntimeLoader = @MainActor () -> Task<AppRuntime, Error>

    static let syncTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync"
    private var runtimeLoader: RuntimeLoader?
    private var downloads: DownloadService?
    private weak var sync: GPodderSyncService?
    private weak var playbackController: PlaybackController?
    private var backgroundEventsCompletion: (() -> Void)?
    private var playbackPushTask: Task<Void, Never>?
    private var playbackTaskID = UIBackgroundTaskIdentifier.invalid
    private var playbackTaskGeneration = 0
    private var backgroundSyncTask: Task<Void, Never>?
    func setRuntimeLoader(_ loader: @escaping RuntimeLoader) {
        runtimeLoader = loader
    }

    func connect(_ runtime: AppRuntime) {
        let needsPlaybackBinding = sync !== runtime.gPodderSyncService ||
            playbackController !== runtime.playbackController
        downloads = runtime.downloadService
        sync = runtime.gPodderSyncService
        playbackController = runtime.playbackController
        if needsPlaybackBinding {
            runtime.gPodderSyncService.bindPlaybackController(runtime.playbackController)
        }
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
        guard let runtimeTask = runtimeLoader?() else { return }
        Task { @MainActor [weak self] in
            guard let self, let runtime = try? await runtimeTask.value else { return }
            self.connect(runtime)
        }
    }
    private func forwardBackgroundEventsCompletion() {
        guard let downloads, let completion = backgroundEventsCompletion else { return }
        backgroundEventsCompletion = nil
        downloads.completeBackgroundEvents(completion)
    }

    private func handleSyncRefresh(_ task: BGAppRefreshTask) {
        scheduleSyncRefresh()
        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backgroundSyncTask?.cancel()
                await self.sync?.cancelSync()
            }
        }
        backgroundSyncTask = Task { @MainActor [weak self] in
            guard let self else {
                task.setTaskCompleted(success: false)
                return
            }
            guard let runtimeTask = self.runtimeLoader?() else {
                task.setTaskCompleted(success: false)
                self.backgroundSyncTask = nil
                return
            }
            do {
                let runtime = try await runtimeTask.value
                guard !Task.isCancelled else {
                    task.setTaskCompleted(success: false)
                    self.backgroundSyncTask = nil
                    return
                }
                self.connect(runtime)
                await runtime.gPodderSyncService.restore()
                guard !Task.isCancelled else {
                    await runtime.gPodderSyncService.cancelSync()
                    task.setTaskCompleted(success: false)
                    self.backgroundSyncTask = nil
                    return
                }
                try await runtime.gPodderSyncService.syncInBackground()
                task.setTaskCompleted(success: !Task.isCancelled)
            } catch {
                task.setTaskCompleted(success: false)
            }
            self.backgroundSyncTask = nil
        }
    }

    func saveAndSyncPlaybackForBackground(_ application: UIApplication) {
        playbackController?.saveForBackground()
        playbackPushTask?.cancel()
        endPlaybackTask(application)
        playbackTaskGeneration &+= 1
        let generation = playbackTaskGeneration
        playbackTaskID = application.beginBackgroundTask(withName: "PodKnot playback sync") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playbackTaskGeneration == generation else { return }
                self.playbackPushTask?.cancel()
                self.endPlaybackTask(application)
                await self.sync?.cancelPlaybackSync()
            }
        }
        playbackPushTask = Task { @MainActor [weak self] in
            guard let self, let sync = self.sync else { return }
            await sync.pushPlayback()
            guard self.playbackTaskGeneration == generation else { return }
            self.playbackPushTask = nil
            self.endPlaybackTask(application)
        }
    }

    private func endPlaybackTask(_ application: UIApplication) {
        guard playbackTaskID != .invalid else { return }
        application.endBackgroundTask(playbackTaskID)
        playbackTaskID = .invalid
    }
}

@MainActor
@main
struct PodKnotApp: App {
    @UIApplicationDelegateAdaptor(DownloadSessionDelegateBridge.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadTask: Task<AppRuntime, Error>
    @State private var loadID = UUID()
    @State private var phase: RuntimePhase = .loading
    @State private var didStartRuntime = false
    @State private var studioDirectory = StudioDirectory()

    init() {
        let task = AppRuntimeLoader.start()
        _loadTask = State(initialValue: task)
        appDelegate.setRuntimeLoader { AppRuntimeLoader.start() }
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
            if ProcessInfo.processInfo.arguments.contains("--podknot-episode-row-catalog") {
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
        .environment(runtime.downloadService)
        .environment(runtime.gPodderSyncService)
        .environment(studioDirectory)
        .task {
            appDelegate.connect(runtime)
            guard !didStartRuntime else { return }
            didStartRuntime = true
            await runtime.start(appDelegate: appDelegate)
        }
        .onChange(of: scenePhase) {
            let phase = scenePhase
            if phase == .active {
#if DEBUG
                guard !UITestFixtureCatalog.usesConnectedGPodderFixture else { return }
#endif
                Task { await runtime.gPodderSyncService.syncForegroundIfStale() }
            } else if phase == .background {
                appDelegate.saveAndSyncPlaybackForBackground(UIApplication.shared)
                appDelegate.scheduleSyncRefresh()
            }
        }
    }

    private func retry() {
        loadTask = AppRuntimeLoader.replace()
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
