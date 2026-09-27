import BackgroundTasks
import SwiftUI
import PodKnotCore
import UserNotifications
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
    let feedRefreshService: FeedRefreshService
    let notificationService: EpisodeNotificationService
    let maintenance: AppMaintenanceCoordinator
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
        feedRefreshService: FeedRefreshService,
        notificationService: EpisodeNotificationService,
        maintenance: AppMaintenanceCoordinator,
        usesConnectedGPodderFixture: Bool
    ) {
        self.downloadService = downloadService
        self.artworkStore = artworkStore
        self.libraryStore = libraryStore
        self.gPodderSyncService = gPodderSyncService
        self.playbackController = playbackController
        self.playerProxy = playerProxy
        self.systemAudioBridge = systemAudioBridge
        self.feedRefreshService = feedRefreshService
        self.notificationService = notificationService
        self.maintenance = maintenance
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
        let rssClient = RSSClient()
        let feedRefreshService = FeedRefreshService(libraryStore: libraryStore, rssClient: rssClient)
        let notificationService = EpisodeNotificationService(libraryStore: libraryStore)
        libraryStore.onNotificationsSuppressed = { [weak notificationService] feedID in
            Task { @MainActor in await notificationService?.suppressPending(for: feedID) }
        }
        feedRefreshService.attachNotifications(notificationService)
        let maintenance = AppMaintenanceCoordinator(
            library: libraryStore, sync: syncService, feeds: feedRefreshService
        )
        playbackController.bindPlaybackBoundary { [weak maintenance] in
            maintenance?.playbackBoundary()
        }
        return AppRuntime(
            downloadService: downloadService,
            artworkStore: artworkStore,
            libraryStore: libraryStore,
            gPodderSyncService: syncService,
            playbackController: playbackController,
            playerProxy: playerProxy,
            systemAudioBridge: systemAudioBridge,
            rssClient: rssClient,
            feedRefreshService: feedRefreshService,
            notificationService: notificationService,
            maintenance: maintenance,
            usesConnectedGPodderFixture: usesConnectedGPodderFixture
        )
    }

    func start(appDelegate: DownloadSessionDelegateBridge) async {
        await artworkStore.maintain()
        await gPodderSyncService.restore()
        appDelegate.connect(self)
        if !usesConnectedGPodderFixture { maintenance.start() }
        await notificationService.deliverPending()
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
private final class DownloadSessionDelegateBridge: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    typealias RuntimeLoader = @MainActor () -> Task<AppRuntime, Error>

    static let syncTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync"
    static let repairTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync-repair"
    private var runtimeLoader: RuntimeLoader?
    private var downloads: DownloadService?
    private weak var playbackController: PlaybackController?
    private weak var maintenance: AppMaintenanceCoordinator?
    private weak var notifications: EpisodeNotificationService?
    private var earlyResponses: [UNNotificationResponse] = []
    private var backgroundEventsCompletion: (() -> Void)?
    private var playbackTaskID = UIBackgroundTaskIdentifier.invalid
    private var playbackTaskGeneration = 0
    private var backgroundWork: [UUID: Task<Void, Never>] = [:]
    private var scheduledRefresh: Date?
    private var scheduledRepair: Date?
    private var backgroundScheduleGeneration = 0
    func setRuntimeLoader(_ loader: @escaping RuntimeLoader) {
        runtimeLoader = loader
    }

    func connect(_ runtime: AppRuntime) {
        downloads = runtime.downloadService
        playbackController = runtime.playbackController
        maintenance = runtime.maintenance
        notifications = runtime.notificationService
        for response in earlyResponses { runtime.notificationService.receive(response: response) }
        earlyResponses.removeAll()
        runtime.maintenance.onScheduleChanged = { [weak self] refresh, repair in
            self?.scheduleBackgroundRequests(refresh: refresh, repair: repair)
        }
        forwardBackgroundEventsCompletion()
    }

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.syncTaskIdentifier, using: nil) { [weak self] task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { refresh.setTaskCompleted(success: false); return }
                self.handleBackgroundTask(refresh, work: .short, budget: 25)
            }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.repairTaskIdentifier, using: nil) { [weak self] task in
            guard let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { processing.setTaskCompleted(success: false); return }
                self.handleBackgroundTask(processing, work: .repair, budget: 60)
            }
        }
        return true
    }

    private func scheduleBackgroundRequests(refresh: Date?, repair: Date?) {
        let current = Date()
        let refresh = stableDueDate(refresh, existing: scheduledRefresh, now: current)
        let repair = stableDueDate(repair, existing: scheduledRepair, now: current)
        guard refresh != scheduledRefresh || repair != scheduledRepair else { return }
        backgroundScheduleGeneration &+= 1
        let generation = backgroundScheduleGeneration
        BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
            let pendingDates = requests.map { ($0.identifier, $0.earliestBeginDate) }
            Task { @MainActor [weak self] in
                guard let self, self.backgroundScheduleGeneration == generation else { return }
                if self.submitIfChanged(Self.syncTaskIdentifier, date: refresh, pendingDates: pendingDates) {
                    self.scheduledRefresh = refresh
                }
                if self.submitIfChanged(Self.repairTaskIdentifier, date: repair, pendingDates: pendingDates) {
                    self.scheduledRepair = repair
                }
            }
        }
    }

    private func stableDueDate(_ candidate: Date?, existing: Date?, now: Date) -> Date? {
        guard let candidate, candidate <= now, let existing, existing <= now else { return candidate }
        return existing
    }

    private func submitIfChanged(_ identifier: String, date: Date?, pendingDates: [(String, Date?)]) -> Bool {
        let existing = pendingDates.first { $0.0 == identifier }
        if existing?.1 == date { return true }
        if let date, let pendingDate = existing?.1,
           date <= Date(), pendingDate <= Date() {
            return true
        }
        if existing != nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        guard let date else { return true }
        do {
            if identifier == Self.repairTaskIdentifier {
                let request = BGProcessingTaskRequest(identifier: identifier)
                request.requiresExternalPower = true
                request.requiresNetworkConnectivity = true
                request.earliestBeginDate = date
                try BGTaskScheduler.shared.submit(request)
            } else {
                let request = BGAppRefreshTaskRequest(identifier: identifier)
                request.earliestBeginDate = date
                try BGTaskScheduler.shared.submit(request)
            }
            return true
        } catch {
            return false
        }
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
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        guard let runtimeTask = runtimeLoader?() else { return }
        Task { @MainActor in
            guard let runtime = try? await runtimeTask.value else { return }
            await runtime.gPodderSyncService.restore()
            await runtime.notificationService.deliverPending()
            runtime.maintenance.sceneChanged(active: application.applicationState == .active)
        }
    }

    private func forwardBackgroundEventsCompletion() {
        guard let downloads, let completion = backgroundEventsCompletion else { return }
        backgroundEventsCompletion = nil
        downloads.completeBackgroundEvents(completion)
    }

    private func handleBackgroundTask(_ task: BGTask, work: AppMaintenanceCoordinator.GrantWork,
                                      budget: TimeInterval) {
        let id = UUID()
        let deadline = Date().addingTimeInterval(budget)
        task.expirationHandler = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.backgroundWork[id]?.cancel()
                await self.maintenance?.revokeBackgroundGrant(id)
            }
        }
        backgroundWork[id] = Task { @MainActor [weak self] in
            guard let self, let loader = self.runtimeLoader else {
                task.setTaskCompleted(success: false)
                return
            }
            let success: Bool
            if let runtime = try? await loader().value, !Task.isCancelled {
                self.connect(runtime)
                await runtime.gPodderSyncService.restore()
                success = await runtime.maintenance.runBackground(work, deadline: deadline, id: id)
            } else {
                success = false
            }
            task.setTaskCompleted(success: success && !Task.isCancelled)
            self.backgroundWork.removeValue(forKey: id)
        }
    }

    func saveAndSyncPlaybackForBackground(_ application: UIApplication) {
        playbackTaskGeneration &+= 1
        let generation = playbackTaskGeneration
        let grantID = UUID()
        endPlaybackTask(application)
        playbackTaskID = application.beginBackgroundTask(withName: "PodKnot playback checkpoint") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playbackTaskGeneration == generation else { return }
                self.endPlaybackTask(application)
                self.playbackTaskGeneration &+= 1
                await self.maintenance?.revokeBackgroundGrant(grantID)
            }
        }
        let deadline = Date().addingTimeInterval(20)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Cancellation of optional network work never cancels the local checkpoint.
            do {
                try await self.playbackController?.saveAndFlushForBackground()
            } catch {
                self.endPlaybackTask(application)
                return
            }
            guard self.playbackTaskGeneration == generation else { return }
            self.maintenance?.flushBackgroundBoundary()
            if let maintenance = self.maintenance, deadline > Date() {
                _ = await maintenance.runBackground(.short, deadline: deadline, id: grantID)
            }
            guard self.playbackTaskGeneration == generation else { return }
            self.endPlaybackTask(application)
        }
    }

    private func endPlaybackTask(_ application: UIApplication) {
        guard playbackTaskID != .invalid else { return }
        application.endBackgroundTask(playbackTaskID)
        playbackTaskID = .invalid
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        if let notifications { notifications.receive(response: response) }
        else { earlyResponses.append(response) }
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
        .environment(runtime.feedRefreshService)
        .environment(runtime.notificationService)
        .environment(studioDirectory)
        .task {
            appDelegate.connect(runtime)
            guard !didStartRuntime else { return }
            didStartRuntime = true
            runtime.maintenance.sceneChanged(active: scenePhase == .active)
            runtime.maintenance.audioChanged(active: runtime.playerProxy.playback.state == .playing
                || runtime.playerProxy.playback.state == .buffering)
            await runtime.start(appDelegate: appDelegate)
        }
        .onChange(of: scenePhase) {
            let phase = scenePhase
            runtime.maintenance.sceneChanged(active: phase == .active)
            if phase == .active {
                Task { await runtime.notificationService.deliverPending() }
            } else if phase == .background {
                appDelegate.saveAndSyncPlaybackForBackground(UIApplication.shared)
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
