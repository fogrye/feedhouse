#if os(watchOS)
import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class WatchCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: WatchPlayer
    private let artwork: ArtworkStore
    /// Downloads in flight keep their episodes through a prune; nil in fixture runs, which never prune.
    private let downloads: DownloadService?
    private let inbox: CompanionListeningInbox
    /// Fixture runs show a canned iPhone and never sync or apply listening.
    private let isFixture: Bool
    /// When the iPhone last sent its catalog. The watch's own feed refresh waits while it is recent.
    static let lastCatalogKey = "FeedHouse.watch.companion.lastCatalogAt"
    /// Seconds since 1970 of the sync that last delivered the watch's listening changes to the iPhone.
    static let lastListeningSyncKey = "FeedHouse.watch.companion.lastListeningSyncAt"
    /// Seconds since 1970 of the newest complete catalog imported; an older one arriving later is ignored.
    private static let lastCatalogCreatedAtKey = "FeedHouse.watch.companion.lastCatalogCreatedAt"
    private static let pendingListeningKey = "FeedHouse.watch.companion.pendingListening"
    private static let syncInterval: TimeInterval = 30
    private static let listeningChunk = 50
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastSyncAt: Date?
    /// The latest catalog import; imports run one after another.
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    /// The running older-episodes request of each podcast; one at a time per podcast.
    @ObservationIgnored private var loadTasks: [FeedID: Task<Void, Never>] = [:]
    /// Podcasts whose older episodes the iPhone has all delivered. A complete sync clears it, because it also
    /// prunes what the watch holds.
    private(set) var exhaustedFeeds: Set<FeedID> = []
    /// Episode the listener just chose on the iPhone; the player shows it until the iPhone answers.
    private(set) var selecting: EpisodeID?
    /// The player, its options and Now Playing show the iPhone while it is reachable, unless the Watch itself is
    /// playing (it fell back after the iPhone refused or didn't answer), so they never show stale iPhone state.
    var showsPhone: Bool { session.isReachable && !player.isPlaying }

    init(library: LibraryStore, player: WatchPlayer, downloads: DownloadService, artwork: ArtworkStore,
         session: CompanionSession) {
        self.library = library
        self.player = player
        self.downloads = downloads
        self.artwork = artwork
        self.session = session
        isFixture = false
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: Self.pendingListeningKey, restoring: true, keepsMissingEpisodes: false,
            activeEpisode: { [weak player] in player?.activeEpisodeID }
        )
    }

    #if DEBUG
    /// UI tests: a session built from the fixture library, never WatchConnectivity.
    init(uiTestingLibrary library: LibraryStore, player: WatchPlayer, artwork: ArtworkStore) {
        self.library = library
        self.player = player
        self.artwork = artwork
        downloads = nil
        isFixture = true
        let fixture: CompanionRemoteSnapshot?
        if ProcessInfo.processInfo.arguments.contains("--watch-companion-fixture"),
           let episode = library.snapshot.episodes.first {
            let podcast = library.podcast(feedID: episode.id.feedID)
            fixture = CompanionRemoteSnapshot(
                episodeID: episode.id, title: episode.title, podcastTitle: podcast?.title,
                artworkURL: episode.artworkURL ?? podcast?.artworkURL,
                position: 0, duration: episode.duration, isPlaying: false,
                queue: library.snapshot.episodes.prefix(8).map {
                    CompanionQueueItem(
                        episodeID: $0.id, title: $0.title,
                        podcastTitle: library.podcast(feedID: $0.id.feedID)?.title ?? "Podcast"
                    )
                },
                rate: 1
            )
        } else { fixture = nil }
        session = CompanionSession(testFixture: fixture)
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: Self.pendingListeningKey, restoring: false, keepsMissingEpisodes: false,
            activeEpisode: { [weak player] in player?.activeEpisodeID }
        )
    }
    #endif

    static var catalogIsRecent: Bool {
        let last = UserDefaults.standard.double(forKey: lastCatalogKey)
        return Date().timeIntervalSince1970 - last < 6 * 3600
    }

    /// The session itself is started by the application delegate at launch; handlers assigned here receive what
    /// it buffered until now.
    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onCatalog = { [weak self] catalog in
            guard let self else { return }
            _ = self.enqueueImport(catalog)
        }
        session.onActivated = { [weak self] _ in
            guard let self else { return }
            if self.session.isReachable {
                Task { await self.sync() }
            } else {
                // The iPhone can't answer now; its system delivers these when it can.
                self.inbox.export(to: self.session, only: Set(self.changedListening().map(\.episodeID)))
            }
        }
        library.onCompanionListeningChanged = { [weak self] change in
            guard change.origin != .companion else { return }
            self?.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
        }
        session.start()
        observeRemoteArtwork()
        observePlayer()
        observeLibrary()
        Task { await applyPending() }
        if session.isReachable { Task { await sync() } }
    }

    func activate() {
        session.activate()
        Task {
            await applyPending()
            await sync()
        }
    }

    /// Pushes the watch's listening changes to the iPhone and pulls its complete catalog, both as message replies.
    /// One at a time and at most every 30 seconds unless `force`; any failure abandons the pull and the next
    /// trigger retries.
    func sync(force: Bool = false) async {
        guard !isFixture else { return }
        if let syncTask {
            await syncTask.value
            return
        }
        if !force, let lastSyncAt, Date().timeIntervalSince(lastSyncAt) < Self.syncInterval { return }
        guard session.isReachable else { return }
        let task = Task { await self.performSync() }
        syncTask = task
        await task.value
        syncTask = nil
    }

    private func performSync() async {
        let started = Date()
        guard await pushListening(), let catalog = await pullCatalog() else { return }
        // A checkpoint stamped just before the sync may not be in the snapshot yet; resending it is harmless.
        UserDefaults.standard.set(started.timeIntervalSince1970 - 5, forKey: Self.lastListeningSyncKey)
        await enqueueImport(CompanionCatalog(feeds: catalog.feeds, complete: true, createdAt: catalog.createdAt)).value
        lastSyncAt = started
    }

    /// Episodes whose listening state changed after the last acknowledged sync.
    private func changedListening() -> [CompanionListeningUpdate] {
        let last = UserDefaults.standard.double(forKey: Self.lastListeningSyncKey)
        // swiftlint:disable:next view_all_episodes - not a screen; the watch library holds only the iPhone's window
        return library.allEpisodes.compactMap { episode in
            guard let updatedAt = episode.listening.updatedAt, updatedAt.timeIntervalSince1970 > last else { return nil }
            return CompanionListeningUpdate(episodeID: episode.id, state: episode.listening)
        }
    }

    private func pushListening() async -> Bool {
        let updates = changedListening()
        for start in stride(from: 0, to: updates.count, by: Self.listeningChunk) {
            let chunk = Array(updates[start..<min(start + Self.listeningChunk, updates.count)])
            guard await session.sendListening(chunk) else { return false }
        }
        return true
    }

    /// Every page of one catalog generation with the creation time of the catalog it was cut from, or nil when any
    /// page fails.
    private func pullCatalog() async -> (feeds: [CompanionCatalog.Feed], createdAt: Date)? {
        guard let first = await session.catalogPage(generation: nil, index: 0) else { return nil }
        var feeds = first.feeds
        for index in 1..<max(first.count, 1) {
            guard let page = await session.catalogPage(generation: first.generation, index: index),
                  page.generation == first.generation, page.index == index else { return nil }
            feeds += page.feeds
        }
        return (feeds, first.createdAt)
    }

    /// Holds a WatchConnectivity background task open until the content it was woken for has arrived and been
    /// imported; the application delegate completes the task after 10 s regardless.
    func finishBackgroundDelivery() async {
        let deadline = ContinuousClock.now + .seconds(6)
        while session.hasContentPending, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        // The delegate hands content to the main actor in hops that land just after the pending flag clears.
        try? await Task.sleep(for: .milliseconds(500))
        await importTask?.value
        await applyPending()
    }

    /// Older episodes of one podcast from the iPhone, after the oldest the watch has. One request per podcast at
    /// a time: a call made while one runs waits for it and then asks again unless it was cancelled meanwhile or
    /// the podcast is exhausted. An empty page marks the podcast exhausted; a failed request does not.
    func loadMore(_ feedID: FeedID) async {
        while let running = loadTasks[feedID] { await running.value }
        guard !Task.isCancelled, !exhaustedFeeds.contains(feedID) else { return }
        // The request runs on its own task so a view that stops waiting cannot cancel it half way.
        let task = Task {
            await self.fetchOlderEpisodes(of: feedID)
            self.loadTasks[feedID] = nil
        }
        loadTasks[feedID] = task
        await task.value
    }

    private func fetchOlderEpisodes(of feedID: FeedID) async {
        let oldest = library.snapshot.episodes.lazy.filter { $0.id.feedID == feedID }
            .compactMap(\.publicationDate).min() ?? .distantFuture
        guard let page = await session.page(of: feedID, before: oldest) else { return }
        if page.episodeIDs.isEmpty {
            exhaustedFeeds.insert(feedID)
            return
        }
        await enqueueImport(page).value
    }

    private func enqueueImport(_ catalog: CompanionCatalog) -> Task<Void, Never> {
        let previous = importTask
        let task = Task {
            await previous?.value
            await self.importCatalog(catalog)
        }
        importTask = task
        return task
    }

    private func importCatalog(_ catalog: CompanionCatalog) async {
        let last = UserDefaults.standard.double(forKey: Self.lastCatalogCreatedAtKey)
        // A complete catalog older than one already imported (a late file transfer) must not undo it.
        if catalog.complete, catalog.createdAt.timeIntervalSince1970 <= last { return }
        do {
            try await library.importCompanionCatalog(catalog, activeEpisodeID: player.activeEpisodeID)
            if catalog.complete {
                artwork.prefetch(catalog.feeds.compactMap { $0.podcast.artworkURL }, maxPixelSize: 256)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCatalogKey)
                UserDefaults.standard.set(catalog.createdAt.timeIntervalSince1970, forKey: Self.lastCatalogCreatedAtKey)
                exhaustedFeeds.removeAll()
                // Pages from Load More are partial and never prune; their episodes wait for the next full sync.
                let inFlight = downloads?.items.values.compactMap { item -> EpisodeID? in
                    switch item.state {
                    case .queued, .downloading: item.episodeID
                    case .downloaded, .failed, .cancelled: nil
                    }
                } ?? []
                try await library.pruneEpisodes(keeping: catalog.episodeIDs.union(inFlight),
                                                activeEpisodeID: player.activeEpisodeID)
            }
        } catch {
            session.reportImportFailure(error)
        }
        await applyPending()
    }

    private func observePlayer() {
        withObservationTracking {
            _ = player.activeEpisodeID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observePlayer()
                await self.applyPending()
            }
        }
    }

    private func observeRemoteArtwork() {
        withObservationTracking {
            _ = session.remote?.artworkURL
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeRemoteArtwork()
                if let url = self.session.remote?.artworkURL { self.artwork.prefetch([url], maxPixelSize: 256) }
            }
        }
    }

    /// Selects an episode on the iPhone while the player already shows it.
    func selectOnPhone(_ id: EpisodeID) async -> Bool {
        selecting = id
        defer { selecting = nil }
        return await session.select(id)
    }

    private func observeLibrary() {
        withObservationTracking {
            _ = library.snapshot.episodes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLibrary()
                await self.applyPending()
            }
        }
    }

    private func enqueue(_ changes: [CompanionListeningUpdate]) {
        inbox.enqueue(changes)
        Task { await applyPending() }
    }

    /// Applies run one after another, so a call made while one is running still waits for a full pass of its own.
    private func applyPending() async {
        if isFixture { return }
        let previous = applyTask
        let task = Task {
            await previous?.value
            await self.inbox.apply()
        }
        applyTask = task
        await task.value
    }
}
#endif
