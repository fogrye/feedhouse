import Foundation
import FeedHouseCore

@MainActor
final class AppRuntime {
    let downloadService: DownloadService
    let mediaCache: MediaCache
    let artworkStore: ArtworkStore
    let libraryStore: LibraryStore
    let gPodderSyncService: GPodderSyncService
    let playbackController: PlaybackController
    let groupLibrary: GroupLibrary
    let upNextPlanner: UpNextPlanner
    let playerProxy: PlayerProxy
    let systemAudioBridge: SystemAudioBridge
    let widgetBridge: WidgetBridge
    let companion: PhoneCompanion
    let feedRefreshService: FeedRefreshService
    let notificationService: EpisodeNotificationService
    let maintenance: AppMaintenanceCoordinator
    let podcastSpeeds: PodcastSpeeds
    let episodeActions: EpisodeActions
    let discoveryClients: DiscoveryClients
    let studioDirectory: StudioDirectory
    let discoverDirectory: DiscoverDirectory
    let backupService: ICloudBackupService
    let transcriptService: TranscriptService
    private let usesConnectedGPodderFixture: Bool

    private init(
        downloadService: DownloadService,
        mediaCache: MediaCache,
        artworkStore: ArtworkStore,
        libraryStore: LibraryStore,
        gPodderSyncService: GPodderSyncService,
        playbackController: PlaybackController,
        groupLibrary: GroupLibrary,
        upNextPlanner: UpNextPlanner,
        playerProxy: PlayerProxy,
        systemAudioBridge: SystemAudioBridge,
        feedRefreshService: FeedRefreshService,
        notificationService: EpisodeNotificationService,
        maintenance: AppMaintenanceCoordinator,
        podcastSpeeds: PodcastSpeeds,
        discoveryClients: DiscoveryClients,
        backupService: ICloudBackupService,
        transcriptService: TranscriptService,
        usesConnectedGPodderFixture: Bool
    ) {
        self.downloadService = downloadService
        self.mediaCache = mediaCache
        self.artworkStore = artworkStore
        self.libraryStore = libraryStore
        self.gPodderSyncService = gPodderSyncService
        self.playbackController = playbackController
        self.groupLibrary = groupLibrary
        self.upNextPlanner = upNextPlanner
        let companion = PhoneCompanion(
            library: libraryStore, player: playerProxy, controller: playbackController,
            keptFeedIDs: { [groupLibrary, libraryStore] in
                GroupAutomation.keptFeedIDs(groups: groupLibrary.groups, podcasts: libraryStore.podcasts)
            }
        )
        self.companion = companion
        // Widget buttons run in this process, possibly launched in the background for them: the handler is in place
        // as soon as the runtime exists.
        let widgetBridge = WidgetBridge(
            controller: playbackController, planner: upNextPlanner, groups: groupLibrary, library: libraryStore,
            artworkStore: artworkStore, pushComplication: { companion.session.pushComplicationNowPlaying($0) }
        )
        self.widgetBridge = widgetBridge
        WidgetActionRouter.actions = widgetBridge
        self.playerProxy = playerProxy
        self.systemAudioBridge = systemAudioBridge
        self.feedRefreshService = feedRefreshService
        self.notificationService = notificationService
        self.maintenance = maintenance
        self.podcastSpeeds = podcastSpeeds
        self.discoveryClients = discoveryClients
        self.episodeActions = EpisodeActions(library: libraryStore, player: playerProxy)
        self.studioDirectory = StudioDirectory(client: discoveryClients.directory)
        self.discoverDirectory = DiscoverDirectory(client: discoveryClients.directory)
        self.backupService = backupService
        self.transcriptService = transcriptService
        self.usesConnectedGPodderFixture = usesConnectedGPodderFixture
    }

    static func load() async throws -> AppRuntime {
        let artworkStore = ArtworkStore()
#if DEBUG
        let scenario = UITestFixtureCatalog.currentScenario
        let libraryStore: LibraryStore
        var restoredFromBackup = false
        if let scenario {
            libraryStore = try await UITestFixtureCatalog.makeLibraryStore(for: scenario)
            if UITestFixtureCatalog.resetsState {
                try await UITestFixtureCatalog.seed(scenario, into: libraryStore)
            }
        } else {
            (libraryStore, restoredFromBackup) = try await openLibrary()
        }
        let mediaCache = try MediaCache(
            directory: scenario.map { try UITestFixtureCatalog.mediaCacheDirectory(for: $0) }
        )
        let fixtureEngine = scenario.map { _ in UITestFixtureCatalog.playbackEngine() }
        let engine: any PlaybackEngine = fixtureEngine ?? AVPlayerPlaybackEngine(mediaCache: mediaCache)
        // Fixture episodes play in a manual engine; their made-up URLs must not reach the network.
        let playbackCache = fixtureEngine == nil ? mediaCache : nil
        let downloadDirectory = try scenario.map { try UITestFixtureCatalog.downloadsDirectory(for: $0) }
        let transcriptsDirectory = try scenario.map { try UITestFixtureCatalog.transcriptsDirectory(for: $0) }
        let downloadSessionConfiguration = scenario.map {
            UITestFixtureCatalog.downloadSessionConfiguration(for: $0)
        }
        let discoveryClients = DiscoveryClients(
            directory: scenario.map { UITestFixtureCatalog.directoryClient(for: $0) } ?? PodcastDirectoryClient(),
            rss: scenario.map { UITestFixtureCatalog.rssClient(for: $0) } ?? RSSClient()
        )
#else
        let (libraryStore, restoredFromBackup) = try await openLibrary()
        let mediaCache = try MediaCache()
        let engine: any PlaybackEngine = AVPlayerPlaybackEngine(mediaCache: mediaCache)
        let playbackCache: MediaCache? = mediaCache
        let downloadDirectory: URL? = nil
        let transcriptsDirectory: URL? = nil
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
        if restoredFromBackup {
            // Downloaded audio isn't in the backup; drop records whose files aren't on this device.
            for (episodeID, item) in downloadService.items where item.state == .failed(.missingFile) {
                await downloadService.remove(episodeID)
            }
        }
        migrateLegacyDefaultRate(from: libraryStore)
        _ = try? await libraryStore.purgeUnfollowed()
        let statisticsURL: URL?
#if DEBUG
        if let scenario {
            // Fixture runs keep their own listening, which the reset deletes with the rest of the scenario.
            statisticsURL = try UITestFixtureCatalog.fixtureDirectory(for: scenario)
                .appendingPathComponent(ListeningStatistics.fileName)
        } else {
            statisticsURL = libraryStore.storeURL == nil ? nil : try? ListeningStatistics.defaultFileURL
        }
#else
        statisticsURL = libraryStore.storeURL == nil ? nil : try? ListeningStatistics.defaultFileURL
#endif
        let statistics = ListeningStatistics(fileURL: statisticsURL)
#if DEBUG
        let segmentStore = try scenario.map { try UITestFixtureCatalog.segmentStore(for: $0) } ?? SegmentStore()
#else
        let segmentStore = SegmentStore()
#endif
        let playbackController = PlaybackController(
            library: libraryStore, downloads: downloadService, mediaCache: playbackCache, engine: engine,
            statistics: statistics,
            defaultRate: { [libraryStore] episodeID in
                PlaybackPreferences.startRate(forPodcast: libraryStore.podcast(feedID: episodeID.feedID)?.podcastGUID)
            },
            segmentStore: segmentStore,
            streamSizes: .shared
        )
        let playerProxy = PlayerProxy(controller: playbackController, artworkStore: artworkStore)
        let podcastSpeeds = PodcastSpeeds(library: libraryStore, player: playerProxy)
        playbackController.onRateChosen = { [weak podcastSpeeds] in podcastSpeeds?.rateChosen($1, in: $0) }
        // After the store opened and fixtures seeded: fixtures write groups into user defaults.
        let groupLibrary = GroupLibrary()
        let upNextPlanner = UpNextPlanner(
            groups: groupLibrary, library: libraryStore,
            savings: SectionSavings(library: libraryStore, segmentStore: segmentStore, streamSizes: .shared)
        )
        playbackController.queueOrdering = upNextPlanner
        upNextPlanner.attach(player: playerProxy, controller: playbackController)
        statistics.playingGroupID = { [weak upNextPlanner] in upNextPlanner?.playingFromGroupID }
#if DEBUG
        if scenario != nil, ProcessInfo.processInfo.arguments.contains("--feedhouse-listening-statistics") {
            statistics.replaceForFixtures(UITestFixtureCatalog.listeningStatisticsCounters(
                feedIDs: libraryStore.podcasts.map(\.feedID),
                groupIDs: groupLibrary.groups.map(\.id),
                now: Date(), calendar: .current
            ))
        }
#endif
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
        let cloudModel = scenario != nil ? UITestFixtureCatalog.makeCloudModelClient() : CloudModelClient()
#else
        let syncService = GPodderSyncService(libraryStore: libraryStore, playbackController: playbackController)
        let usesConnectedGPodderFixture = false
        let cloudModel = CloudModelClient()
#endif
        playbackController.onTimelineMismatch = { [weak syncService] in syncService?.reportTimelineMismatch($0) }
        discoveryClients.sources = syncService
#if DEBUG
        if scenario != nil, let fixture = FixtureSearchSources.requested { discoveryClients.sources = fixture }
#endif
        syncService.queueSync.attach(groups: groupLibrary, planner: upNextPlanner)
        let feedRefreshService = FeedRefreshService(libraryStore: libraryStore, rssClient: discoveryClients.rss)
        let notificationService = EpisodeNotificationService(libraryStore: libraryStore)
        // Per-podcast settings follow a podcast whose feed starts declaring its GUID (or moves).
        libraryStore.onPodcastGUIDsChanged = { SyncedSettings.movePodcastSettings($0, in: .standard) }
        libraryStore.onNotificationsSuppressed = { [weak notificationService] feedID in
            Task { @MainActor in await notificationService?.suppressPending(for: feedID) }
        }
        libraryStore.onUnfollowed = { [weak libraryStore, weak downloadService] feedID in
            guard let libraryStore, let downloadService else { return }
            var kept = Set(libraryStore.session.queue)
            if let current = libraryStore.session.current { kept.insert(current) }
            Task { @MainActor in await downloadService.removeDownloads(inFeed: feedID, keeping: kept) }
        }
        feedRefreshService.attachNotifications(notificationService)
        let maintenance = AppMaintenanceCoordinator(
            library: libraryStore, sync: syncService, feeds: feedRefreshService
        )
        playbackController.onListeningPaused = { [weak maintenance] in maintenance?.listeningPaused() }
        playbackController.onListeningResumed = { [weak maintenance] in maintenance?.listeningResumed() }
        let downloadAutomation = DownloadAutomation(library: libraryStore, downloads: downloadService, groups: groupLibrary)
        feedRefreshService.attachDownloadAutomation(downloadAutomation)
        feedRefreshService.attachUpNextPlanner(upNextPlanner)
        maintenance.downloadAutomation = downloadAutomation
#if DEBUG
        // Fixture runs reset download settings; they must not reach the listener's iCloud.
        let syncsSettings = scenario == nil
#else
        let syncsSettings = true
#endif
        // Seeds the notification setting from the library before iCloud's copy is read.
        await notificationService.migrateLegacyPreference()
        PlaybackPreferences.removeRetiredKeys()
        // Settings follow the listener only while iCloud Backup is on; the backup service starts and stops it.
        let cloudSettings = syncsSettings ? CloudSettingsSync(keys: SyncedSettings.keys) : nil
        downloadAutomation.cloudSettings = cloudSettings
        let backupService = ICloudBackupService(
            library: libraryStore, statistics: statistics,
            staging: syncsSettings ? try? restoreStaging() : nil, settingsSync: cloudSettings
        )
        return AppRuntime(
            downloadService: downloadService, mediaCache: mediaCache, artworkStore: artworkStore,
            libraryStore: libraryStore,
            gPodderSyncService: syncService, playbackController: playbackController,
            groupLibrary: groupLibrary, upNextPlanner: upNextPlanner,
            playerProxy: playerProxy, systemAudioBridge: systemAudioBridge,
            feedRefreshService: feedRefreshService, notificationService: notificationService,
            maintenance: maintenance, podcastSpeeds: podcastSpeeds, discoveryClients: discoveryClients,
            backupService: backupService,
            transcriptService: TranscriptService(
                store: TranscriptStore(
                    directory: transcriptsDirectory ?? TranscriptStore.applicationSupport("Transcripts")
                ),
                library: libraryStore,
                cloud: cloudModel
            ),
            usesConnectedGPodderFixture: usesConnectedGPodderFixture
        )
    }

    private static func restoreStaging() throws -> LibraryRestoreStaging {
        try LibraryRestoreStaging.standard(
            storeURL: LibraryDatabase.defaultStoreURL(), statisticsURL: ListeningStatistics.defaultFileURL
        )
    }

    /// When this iPhone first ran a build that records follow dates; stored on first use.
    private static func followDatesSince(defaults: UserDefaults = .standard) -> Date {
        if let date = defaults.object(forKey: LibraryStore.followDatesSinceKey) as? Date { return date }
        let now = Date()
        defaults.set(now, forKey: LibraryStore.followDatesSinceKey)
        return now
    }

    /// Applies a restore staged from iCloud before the store opens, falling back to the replaced library.
    private static func openLibrary() async throws -> (LibraryStore, restored: Bool) {
        let staging = try restoreStaging()
        let restored: Bool
        do {
            restored = try staging.apply()
        } catch {
            Diagnostics.log(.lifecycle, "Restore from backup could not be applied: \(error)")
            restored = false
        }
        let floor = followDatesSince()
        guard restored else { return (try await LibraryStore.open(followDatesSince: floor), false) }
        let libraryStore: LibraryStore
        do {
            libraryStore = try await LibraryStore.open(followDatesSince: floor)
        } catch {
            Diagnostics.log(.lifecycle, "Restored library failed to open: \(error)")
            staging.rollback()
            return (try await LibraryStore.open(followDatesSince: floor), false)
        }
        // Downloads aren't in a backup: keep this iPhone's own files where the restored library has the episode.
        let known = Set(libraryStore.allEpisodes.map(\.id))
        for (episodeID, download) in staging.replacedDownloads() where known.contains(episodeID) {
            try? await libraryStore.recordDownload(
                episodeID: episodeID, relativePath: download.relativePath, byteCount: download.byteCount
            )
        }
        if let settings = staging.stagedSettings { SyncedSettings.apply(settings, to: .standard) }
        staging.commit()
        // Backups made before sanitizing carried the source device's gPodder account; it belongs to that device.
        try? await libraryStore.removeSyncAccount()
        return (libraryStore, true)
    }

    /// The default speed used to be the last speed saved with the playback session; it's a setting now.
    private static func migrateLegacyDefaultRate(from library: LibraryStore, defaults: UserDefaults = .standard) {
        guard library.storeURL != nil, defaults.object(forKey: PlaybackPreferences.defaultRateKey) == nil else { return }
        let rate = library.session.rate
        defaults.set(rate.isFinite && rate > 0 ? rate : 1, forKey: PlaybackPreferences.defaultRateKey)
    }

    func start(appDelegate: AppDelegate) async {
        await artworkStore.maintain()
        await gPodderSyncService.restore()
        appDelegate.connect(self)
        // Resolving iCloud can wait on the network; keep it off the launch path.
        Task { await backupService.refresh() }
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
