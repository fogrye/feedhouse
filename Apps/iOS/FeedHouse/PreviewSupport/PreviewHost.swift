#if DEBUG
import Foundation
import FeedHouseCore
import SwiftUI

/// Each host owns its own transient library, settings and service graph.
enum PreviewScenario {
    case empty
    case populated
    case paused
    case buffering
}

@MainActor
final class PreviewContext {
    let library: LibraryStore
    let player: PlayerProxy
    let groups: GroupLibrary
    let planner: UpNextPlanner
    let statistics: ListeningStatistics
    let downloads: DownloadService
    let mediaCache: MediaCache
    let artwork: ArtworkStore
    let sync: GPodderSyncService
    let feedRefresh: FeedRefreshService
    let notifications: EpisodeNotificationService
    let episodeActions: EpisodeActions
    let discoveryClients: DiscoveryClients
    let studioDirectory: StudioDirectory
    let discoverDirectory: DiscoverDirectory
    let backup: ICloudBackupService
    let transcripts: TranscriptService
    let podcastSpeeds: PodcastSpeeds
    let morph: PlayerMorphCoordinator
    let podcast: StoredPodcast
    let episode: StoredEpisode
    let prepared: PreparedSnapshot
    let defaults: UserDefaults

    // Retains isolated directories and settings for the lifetime of the preview.
    private let resources: PreviewResources

    init(scenario: PreviewScenario, titles: PreviewSamples.Titles = PreviewSamples.Titles()) async throws {
        let resources = try PreviewResources()
        let library = try await LibraryStore.open(inMemory: true)
        let samples = try await PreviewSamples.seed(library, scenario: scenario, titles: titles)
        let session = URLSession(configuration: PreviewResources.offlineSessionConfiguration())
        let artwork = ArtworkStore(
            session: session,
            diskCache: ArtworkDiskCache(directory: resources.directory.appendingPathComponent("Artwork"))
        )
        let downloads = try DownloadService(
            library: library,
            directory: resources.directory.appendingPathComponent("Downloads"),
            sessionConfiguration: PreviewResources.offlineSessionConfiguration()
        )
        let engine = ManualPlaybackEngine(automaticallyPrepare: true)
        let controller = PlaybackController(library: library, downloads: downloads, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: artwork)
        let groups = GroupLibrary(defaults: resources.defaults)
        let planner = UpNextPlanner(groups: groups, library: library)
        controller.queueOrdering = planner
        planner.attach(player: player, controller: controller)
        if scenario != .empty {
            engine.emitPrepared(duration: samples.episode.duration)
            if scenario == .paused {
                engine.emitTime(768)
                engine.emitTransport(isPlaying: false)
            } else if scenario == .buffering {
                controller.resumePlayback()
                engine.emitBuffering()
            } else {
                engine.emitTime(330)
                engine.emitTransport(isPlaying: true)
            }
        }
        let clients = DiscoveryClients(
            directory: PodcastDirectoryClient(session: session),
            rss: RSSClient(session: session)
        )
        let notifications = EpisodeNotificationService(libraryStore: library, center: PreviewNotificationCenter())
        let feedRefresh = FeedRefreshService(libraryStore: library, rssClient: clients.rss)
        feedRefresh.attachNotifications(notifications)
        let sync = GPodderSyncService(
            libraryStore: library,
            playbackController: controller,
            stateStore: GPodderStateStore(
                defaultsSuiteName: resources.suiteName,
                secrets: PreviewSecrets(),
                directory: resources.directory.appendingPathComponent("GPodder")
            ),
            transportFactory: { configuration, password, capabilities in
                GPodderClient(configuration: configuration, password: password, session: session,
                              persistedCapabilities: capabilities)
            }
        )
        clients.sources = sync
        self.library = library
        self.player = player
        self.groups = groups
        podcastSpeeds = PodcastSpeeds(library: library, player: player, defaults: resources.defaults, isActive: { true })
        self.planner = planner
        self.downloads = downloads
        mediaCache = try MediaCache(
            directory: resources.directory.appendingPathComponent("MediaCache"),
            defaults: resources.defaults,
            sessionConfiguration: PreviewResources.offlineSessionConfiguration()
        )
        self.artwork = artwork
        self.sync = sync
        self.feedRefresh = feedRefresh
        self.notifications = notifications
        episodeActions = EpisodeActions(library: library, player: player)
        discoveryClients = clients
        studioDirectory = StudioDirectory(client: clients.directory)
        discoverDirectory = DiscoverDirectory(client: clients.directory)
        transcripts = TranscriptService(
            store: TranscriptStore(directory: resources.directory.appendingPathComponent("Transcripts")),
            transcriber: OnDeviceTranscriber(
                modelsDirectory: resources.directory.appendingPathComponent("TranscriptionModels")
            ),
            session: session
        )
        morph = PlayerMorphCoordinator()
        podcast = samples.podcast
        episode = samples.episode
        if scenario == .empty {
            prepared = PreviewSamples.prepared(podcast: samples.podcast, episode: samples.episode)
        } else {
            guard let active = player.prepared else { throw PreviewSampleError.playbackSelectionFailed }
            prepared = active
        }
        defaults = resources.defaults
        statistics = controller.listeningStatistics
        backup = ICloudBackupService(
            library: library, statistics: controller.listeningStatistics, staging: nil,
            defaults: resources.defaults, containerURL: { nil }
        )
        self.resources = resources
    }
}

extension View {
    /// Supplies every service a preview context owns; snapshot tests render with the same graph.
    func previewEnvironment(_ context: PreviewContext) -> some View {
        environment(context.library)
            .environment(context.player)
            .environment(context.groups)
            .environment(context.planner)
            .environment(context.statistics)
            .environment(context.downloads)
            .environment(context.mediaCache)
            .environment(context.artwork)
            .environment(context.sync)
            .environment(context.feedRefresh)
            .environment(context.notifications)
            .environment(context.episodeActions)
            .environment(context.discoveryClients)
            .environment(context.studioDirectory)
            .environment(context.discoverDirectory)
            .environment(context.backup)
            .environment(context.transcripts)
            .environment(context.podcastSpeeds)
            .environment(context.morph)
            .defaultAppStorage(context.defaults)
            .tint(AppTheme.primary)
    }
}

/// Does not wrap its content in NavigationStack; callers can choose their own presentation.
struct PreviewHost<Content: View>: View {
    private let scenario: PreviewScenario
    private let content: @MainActor (PreviewContext) -> Content
    @State private var phase: Phase = .loading

    init(_ scenario: PreviewScenario = .populated, @ViewBuilder content: @escaping @MainActor (PreviewContext) -> Content) {
        self.scenario = scenario
        self.content = content
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Preparing preview…")
            case .failed(let message):
                ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(message))
            case .ready(let context):
                content(context)
                    .previewEnvironment(context)
            }
        }
        .task {
            guard case .loading = phase else { return }
            do {
                phase = .ready(try await PreviewContext(scenario: scenario))
            } catch {
                phase = .failed(String(describing: error))
            }
        }
    }

    private enum Phase {
        case loading
        case failed(String)
        case ready(PreviewContext)
    }
}
#endif
