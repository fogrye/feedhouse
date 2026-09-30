import Foundation
import PodKnotCore

@MainActor
final class AppRuntime {
    let downloadService: DownloadService
    let artworkStore: ArtworkStore
    let libraryStore: LibraryStore
    let gPodderSyncService: GPodderSyncService
    let playbackController: PlaybackController
    let playerProxy: PlayerProxy
    let systemAudioBridge: SystemAudioBridge
    let companion: PhoneCompanion
    let feedRefreshService: FeedRefreshService
    let notificationService: EpisodeNotificationService
    let maintenance: AppMaintenanceCoordinator
    let episodeActions: EpisodeActions
    let discoveryClients: DiscoveryClients
    let studioDirectory: StudioDirectory
    let discoverDirectory: DiscoverDirectory
    private let usesConnectedGPodderFixture: Bool

    private init(
        downloadService: DownloadService,
        artworkStore: ArtworkStore,
        libraryStore: LibraryStore,
        gPodderSyncService: GPodderSyncService,
        playbackController: PlaybackController,
        playerProxy: PlayerProxy,
        systemAudioBridge: SystemAudioBridge,
        feedRefreshService: FeedRefreshService,
        notificationService: EpisodeNotificationService,
        maintenance: AppMaintenanceCoordinator,
        discoveryClients: DiscoveryClients,
        usesConnectedGPodderFixture: Bool
    ) {
        self.downloadService = downloadService
        self.artworkStore = artworkStore
        self.libraryStore = libraryStore
        self.gPodderSyncService = gPodderSyncService
        self.playbackController = playbackController
        self.companion = PhoneCompanion(
            library: libraryStore, player: playerProxy, controller: playbackController
        )
        self.playerProxy = playerProxy
        self.systemAudioBridge = systemAudioBridge
        self.feedRefreshService = feedRefreshService
        self.notificationService = notificationService
        self.maintenance = maintenance
        self.discoveryClients = discoveryClients
        self.episodeActions = EpisodeActions(library: libraryStore, player: playerProxy)
        self.studioDirectory = StudioDirectory(client: discoveryClients.directory)
        self.discoverDirectory = DiscoverDirectory(client: discoveryClients.directory)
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
        let downloadDirectory = try scenario.map { try UITestFixtureCatalog.downloadsDirectory(for: $0) }
        let downloadSessionConfiguration = scenario.map {
            UITestFixtureCatalog.downloadSessionConfiguration(for: $0)
        }
        let discoveryClients = DiscoveryClients(
            directory: scenario.map { UITestFixtureCatalog.directoryClient(for: $0) } ?? PodcastDirectoryClient(),
            rss: scenario.map { UITestFixtureCatalog.rssClient(for: $0) } ?? RSSClient()
        )
#else
        let libraryStore = try await LibraryStore.open()
        let engine: any PlaybackEngine = AVPlayerPlaybackEngine()
        let downloadDirectory: URL? = nil
        let downloadSessionConfiguration: URLSessionConfiguration? = nil
        let discoveryClients = DiscoveryClients(directory: PodcastDirectoryClient(), rss: RSSClient())
#endif
        let downloadService = try DownloadService(
            library: libraryStore, directory: downloadDirectory,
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
            library: libraryStore, downloads: downloadService, engine: engine
        )
        let playerProxy = PlayerProxy(controller: playbackController, artworkStore: artworkStore)
        let systemAudioBridge = SystemAudioBridge(controller: playbackController, artworkStore: artworkStore)
#if DEBUG
        if let scenario, let fixtureEngine {
            UITestFixtureCatalog.configure(fixtureEngine, for: scenario, controller: playbackController)
        }
        let syncService: GPodderSyncService
        if let scenario {
            syncService = try UITestFixtureCatalog.makeGPodderSyncService(
                for: scenario, libraryStore: libraryStore, playbackController: playbackController
            )
        } else {
            syncService = GPodderSyncService(libraryStore: libraryStore, playbackController: playbackController)
        }
        let usesConnectedGPodderFixture = UITestFixtureCatalog.usesConnectedGPodderFixture
#else
        let syncService = GPodderSyncService(libraryStore: libraryStore, playbackController: playbackController)
        let usesConnectedGPodderFixture = false
#endif
        let feedRefreshService = FeedRefreshService(libraryStore: libraryStore, rssClient: discoveryClients.rss)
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
            downloadService: downloadService, artworkStore: artworkStore, libraryStore: libraryStore,
            gPodderSyncService: syncService, playbackController: playbackController,
            playerProxy: playerProxy, systemAudioBridge: systemAudioBridge,
            feedRefreshService: feedRefreshService, notificationService: notificationService,
            maintenance: maintenance, discoveryClients: discoveryClients,
            usesConnectedGPodderFixture: usesConnectedGPodderFixture
        )
    }

    func start(appDelegate: AppDelegate) async {
        await artworkStore.maintain()
        await gPodderSyncService.restore()
        appDelegate.connect(self)
        if !usesConnectedGPodderFixture { maintenance.start() }
        companion.start()
        await notificationService.deliverPending()
    }
}

@MainActor
final class AppRuntimeLoader {
    private var task: Task<AppRuntime, Error>?

    func start() -> Task<AppRuntime, Error> {
        if let task { return task }
        return replace()
    }

    func replace() -> Task<AppRuntime, Error> {
        let task = Task { try await AppRuntime.load() }
        self.task = task
        return task
    }
}
