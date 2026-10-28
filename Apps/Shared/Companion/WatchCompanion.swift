#if os(watchOS)
import Foundation
import Observation
import OSLog
import FeedHouseCore

@MainActor @Observable
final class WatchCompanion {
    let session: CompanionSession
    /// What every watch view uses for playback; routes between the iPhone and the Watch's own player.
    let playback: WatchPlaybackProxy
    private let library: LibraryStore
    private let player: WatchPlayer
    private let artwork: ArtworkStore
    /// Downloads in flight keep their episodes through a prune; nil in fixture runs, which never prune.
    private let downloads: DownloadService?
    private let inbox: CompanionListeningInbox
    /// Downloads for the feeds the iPhone's groups keep on the Watch; nil in fixture runs, which never download.
    private let keptDownloads: WatchKeptDownloads?
    /// The Watch's copy of the playback session it shares with the iPhone.
    private let replica: CompanionSessionReplica
    /// Whether the player was playing (or starting) at the last session observation; a change is a use.
    @ObservationIgnored private var wasPlaying = false
    /// Applying the iPhone's session; the player and library changes it makes aren't the listener's.
    @ObservationIgnored private var isAdopting = false
    /// The latest session adoption; adoptions run one after another.
    @ObservationIgnored private var adoptTask: Task<Void, Never>?
    @ObservationIgnored private var sessionPublish: Task<Void, Never>?
    /// Fixture runs show a canned iPhone and never sync or apply listening.
    private let isFixture: Bool
    /// When the iPhone last sent its catalog. The watch's own feed refresh waits while it is recent.
    static let lastCatalogKey = "FeedHouse.watch.companion.lastCatalogAt"
    /// Seconds since 1970 of the sync that last delivered the watch's listening changes to the iPhone.
    static let lastListeningSyncKey = "FeedHouse.watch.companion.lastListeningSyncAt"
    /// Seconds since 1970 of the newest complete catalog imported; an older one arriving later is ignored.
    private static let lastCatalogCreatedAtKey = "FeedHouse.watch.companion.lastCatalogCreatedAt"
    /// `CompanionCatalog.contentDigest` of the newest complete catalog imported, which the iPhone's snapshots
    /// are compared with. Absent after an import without one.
    private static let lastCatalogDigestKey = "FeedHouse.watch.companion.lastCatalogDigest"
    private static let pendingListeningKey = "FeedHouse.watch.companion.pendingListening"
    private static let sessionKey = "FeedHouse.watch.companion.session"
    private static let syncInterval: TimeInterval = 30
    private static let listeningChunk = 50
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var lastSyncAt: Date?
    /// The last catalog digest seen in the iPhone's snapshots. Every snapshot and reply replaces `session.remote`,
    /// so only a new value is news.
    @ObservationIgnored private var lastRemoteCatalogDigest: String?
    /// The latest catalog import; imports run one after another.
    @ObservationIgnored private var importTask: Task<Void, Never>?
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    /// The running older-episodes request of each podcast; one at a time per podcast.
    @ObservationIgnored private var loadTasks: [FeedID: Task<Void, Never>] = [:]
    /// Podcasts whose older episodes the iPhone has all delivered. A complete sync clears it, because it also
    /// prunes what the watch holds.
    private(set) var exhaustedFeeds: Set<FeedID> = []

    init(library: LibraryStore, player: WatchPlayer, downloads: DownloadService, artwork: ArtworkStore,
         session: CompanionSession) {
        self.library = library
        self.player = player
        self.downloads = downloads
        self.artwork = artwork
        self.session = session
        playback = WatchPlaybackProxy(session: session, player: player, library: library)
        isFixture = false
        keptDownloads = WatchKeptDownloads(
            library: library, downloads: downloads, activeEpisode: { [weak player] in player?.activeEpisodeID }
        )
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: Self.pendingListeningKey, restoring: true, keepsMissingEpisodes: false,
            activeEpisode: { [weak player] in player?.activeEpisodeID }
        )
        replica = CompanionSessionReplica(defaultsKey: Self.sessionKey, initialChangedAt: .distantPast)
        playback.adoptPhoneSession = { [weak self] in await self?.adoptPhoneSession() }
    }

    #if DEBUG
    /// UI tests: a session built from the fixture library, never WatchConnectivity.
    init(uiTestingLibrary library: LibraryStore, player: WatchPlayer, artwork: ArtworkStore) {
        self.library = library
        self.player = player
        self.artwork = artwork
        downloads = nil
        keptDownloads = nil
        isFixture = true
        var fixture: CompanionRemoteSnapshot?
        if ProcessInfo.processInfo.arguments.contains("--watch-companion-fixture"),
           let episode = library.snapshot.episodes.first {
            let podcast = library.podcast(feedID: episode.id.feedID)
            var snapshot = CompanionRemoteSnapshot(
                episodeID: episode.id, title: episode.title, podcastTitle: podcast?.title,
                artworkURL: episode.artworkURL ?? podcast?.artworkURL,
                position: 0, duration: episode.duration, isPlaying: false, state: .paused,
                queue: library.snapshot.episodes.prefix(8).map {
                    CompanionQueueItem(
                        episodeID: $0.id, title: $0.title,
                        podcastTitle: library.podcast(feedID: $0.id.feedID)?.title ?? "Podcast"
                    )
                },
                rate: 1
            )
            snapshot.session = CompanionFixtureCommands.session(of: snapshot, at: Date())
            fixture = snapshot
        }
        let session = CompanionSession(testFixture: fixture)
        self.session = session
        playback = WatchPlaybackProxy(session: session, player: player, library: library)
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: Self.pendingListeningKey, restoring: false, keepsMissingEpisodes: false,
            activeEpisode: { [weak player] in player?.activeEpisodeID }
        )
        replica = CompanionSessionReplica(defaultsKey: nil, initialChangedAt: .distantPast)
        playback.adoptPhoneSession = { [weak self] in await self?.adoptPhoneSession() }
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
        session.onSession = { [weak self] incoming in
            Task { @MainActor [weak self] in await self?.receive(incoming) }
        }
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
        observeRemoteCatalogDigest()
        observePlayer()
        observeLibrary()
        observeSession()
        recordSession()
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

    /// Pushes the watch's listening changes to the iPhone, then pulls its complete catalog as message replies,
    /// asking with the digest of the catalog it imported: an unchanged catalog costs one small reply, and the
    /// iPhone builds the catalog fresh for it, so no library change it doesn't observe can be missed. `force`
    /// (Refresh Library) pulls whatever the digest. One at a time and at most every 30 seconds unless `force` or
    /// `immediately`; any failure abandons the pull and the next trigger retries.
    func sync(force: Bool = false, immediately: Bool = false) async {
        guard !isFixture else { return }
        if let syncTask {
            await syncTask.value
            return
        }
        if !force, !immediately, let lastSyncAt, Date().timeIntervalSince(lastSyncAt) < Self.syncInterval { return }
        guard session.isReachable else { return }
        let task = Task { await self.performSync(force: force) }
        syncTask = task
        await task.value
        if syncTask == task { syncTask = nil }
    }

    /// The digest of the complete catalog imported, while it can be trusted: not after six hours without one from
    /// the iPhone, when the watch's own feed refresh may have changed its library and a full import undoes that.
    private var importedDigest: String? {
        guard Self.catalogIsRecent else { return nil }
        return UserDefaults.standard.string(forKey: Self.lastCatalogDigestKey)
    }

    private func importedCatalogMatches(_ digest: String?) -> Bool { digest != nil && digest == importedDigest }

    private func performSync(force: Bool) async {
        let started = Date()
        guard await pushListening(), let pull = await pullCatalog(known: force ? nil : importedDigest) else { return }
        // A checkpoint stamped just before the sync may not be in the snapshot yet; resending it is harmless.
        UserDefaults.standard.set(started.timeIntervalSince1970 - 5, forKey: Self.lastListeningSyncKey)
        switch pull {
        case .unchanged:
            Logger.companion.debug("catalog unchanged on the iPhone: nothing pulled")
            // The iPhone just confirmed its catalog; the watch's own feed refresh keeps waiting.
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCatalogKey)
        case .pulled(let catalog):
            await enqueueImport(catalog).value
        }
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

    private enum CatalogPull {
        case unchanged
        case pulled(CompanionCatalog)
    }

    /// Every page of one catalog generation, as a complete catalog with the creation time and digest of the one
    /// it was cut from; `.unchanged` when the iPhone's catalog still has the digest `known`; nil when any page
    /// fails. One notice per pull: how many pages, how many bytes, how long.
    private func pullCatalog(known: String?) async -> CatalogPull? {
        let started = ContinuousClock.now
        guard let reply = await session.catalogPage(generation: nil, index: 0, known: known) else { return nil }
        guard case .page(let first, var bytes) = reply else { return .unchanged }
        var feeds = first.feeds
        for index in 1..<max(first.count, 1) {
            let reply = await session.catalogPage(generation: first.generation, index: index)
            guard case .page(let page, let size)? = reply, page.generation == first.generation, page.index == index
            else { return nil }
            feeds += page.feeds
            bytes += size
        }
        let milliseconds = Int((ContinuousClock.now - started) / .milliseconds(1))
        Logger.companion.notice("catalog pulled: \(first.count) pages, \(bytes) bytes, \(milliseconds) ms")
        return .pulled(CompanionCatalog(
            feeds: feeds, complete: true, createdAt: first.createdAt, digest: first.digest,
            keptFeedIDs: first.keptFeedIDs
        ))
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
        // The catalog the watch holds again (a forced sync, or a file queued for an install it already had): no
        // import, prune or artwork work, which listening changes never needed.
        if catalog.complete, importedCatalogMatches(catalog.digest) {
            Logger.companion.debug("catalog import skipped: same content as the one imported")
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCatalogKey)
            UserDefaults.standard.set(catalog.createdAt.timeIntervalSince1970, forKey: Self.lastCatalogCreatedAtKey)
            await keptDownloads?.reconcile(keptFeeds: catalog.keptFeedIDs)
            return
        }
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
                // Only now: an import that failed half way must be pulled again.
                UserDefaults.standard.set(catalog.digest, forKey: Self.lastCatalogDigestKey)
                await keptDownloads?.reconcile(keptFeeds: catalog.keptFeedIDs)
            }
        } catch {
            session.reportImportFailure(error)
        }
        await applyPending()
        await reapplySession()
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

    /// A new digest in the iPhone's snapshots means its library changed; the watch pulls it now rather than at
    /// its next activation. A sync already under way may be bringing that very catalog, so it finishes first. A
    /// digest seen before is ignored, so a pull that keeps failing waits for the next activation instead of
    /// repeating with every snapshot.
    private func observeRemoteCatalogDigest() {
        withObservationTracking {
            _ = session.remote?.catalogDigest
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeRemoteCatalogDigest()
                let digest = self.session.remote?.catalogDigest
                guard digest != self.lastRemoteCatalogDigest else { return }
                self.lastRemoteCatalogDigest = digest
                guard digest != nil, !self.importedCatalogMatches(digest) else { return }
                await self.syncTask?.value
                guard !self.importedCatalogMatches(digest) else { return }
                await self.sync(immediately: true)
            }
        }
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

    // MARK: Shared session

    private var isPlayerActive: Bool { player.isPlaying || player.isLoading }

    private func localSession() -> CompanionSessionReplica.Local {
        CompanionSessionReplica.Local(episodeID: library.session.current, queue: library.session.queue)
    }

    private func observeSession() {
        withObservationTracking {
            _ = library.session
            _ = player.isPlaying
            _ = player.isLoading
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSession()
                self.recordSession()
            }
        }
    }

    /// Stamps the shared session when the listener changed the episode or Up Next here, or played or paused,
    /// and sends it to the iPhone. Skipped while an adoption writes the iPhone's session, which runs it once done.
    private func recordSession() {
        guard !isAdopting else { return }
        let playing = isPlayerActive
        let used = playing != wasPlaying
        wasPlaying = playing
        guard replica.observe(localSession(), used: used, holds: { [library] in library.episode(id: $0) != nil }) != nil
        else { return }
        Logger.companion.notice("session changed on the Watch")
        publishSession()
    }

    /// Coalesced: starting an episode changes the player and the library a moment apart.
    private func publishSession() {
        sessionPublish?.cancel()
        sessionPublish = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, var shared = self.replica.session else { return }
            shared.listening = shared.episodeID.flatMap { self.library.episode(id: $0)?.listening }
            self.session.publishSession(shared)
        }
    }

    /// The session from the iPhone's last reply, before Play On starts it here.
    private func adoptPhoneSession() async {
        guard let incoming = session.remote?.session else { return }
        await receive(incoming)
    }

    /// The iPhone's session: its listening state of its episode merges by its own clock, so the player opens
    /// where the iPhone is; when the session is newer and the Watch isn't playing, its episode and Up Next
    /// replace the Watch's.
    private func receive(_ incoming: CompanionPlaybackSession) async {
        await adopt(incoming, force: false)
    }

    /// A catalog can bring episodes of the shared session the Watch didn't have when it adopted it.
    private func reapplySession() async {
        guard let shared = replica.session else { return }
        await adopt(shared, force: true)
    }

    private func adopt(_ incoming: CompanionPlaybackSession, force: Bool) async {
        let previous = adoptTask
        let task = Task {
            await previous?.value
            // Whichever session is newer: a pause reply carries the session a packet sent a moment earlier
            // already did, this time with the pause checkpoint's exact position.
            if !self.isFixture, let id = incoming.episodeID, let listening = incoming.listening,
               (listening.updatedAt ?? .distantPast) > (self.library.episode(id: id)?.listening.updatedAt ?? .distantPast) {
                self.inbox.enqueue([CompanionListeningUpdate(episodeID: id, state: listening)])
                await self.applyPending()
            }
            // A change made here that the observer hasn't recorded yet is newer; record it before comparing.
            self.recordSession()
            if !force, self.replica.isPlayedByPhone(incoming, remote: self.session.remote) {
                if self.isPlayerActive {
                    // Both devices play, the iPhone started last: its answer to a handoff never arrived, or the
                    // listener started it by hand. The Watch stops; that's no use of its own.
                    Logger.companion.notice("the iPhone plays too and started last; the Watch stops")
                    self.player.finishHandoff()
                    self.wasPlaying = false
                }
                // Also a Watch that only paused: whatever Play On chose, the iPhone plays, so it is the route.
                self.playback.phoneStartedPlaying()
            }
            guard force || self.replica.isNewer(incoming), !self.isPlayerActive else { return }
            self.isAdopting = true
            await self.apply(incoming)
            self.replica.adopted(incoming, local: self.localSession())
            self.isAdopting = false
            if !force { Logger.companion.notice("took the iPhone's session: \(incoming.queue.count) up next") }
            // A play started while the session was written is this Watch's use, newer than the iPhone's.
            self.recordSession()
        }
        adoptTask = task
        await task.value
    }

    /// Holds what the Watch can of `shared`: its episode when the Watch has it, and Up Next less the episodes
    /// the Watch doesn't have. The next catalog import applies the rest.
    private func apply(_ shared: CompanionPlaybackSession) async {
        if let id = shared.episodeID { await player.adopt(id) }
        let current = library.session.current
        let queue = shared.queue.filter { $0 != current && library.episode(id: $0) != nil }
        guard queue != library.session.queue else { return }
        do {
            try await library.setQueue(queue)
        } catch {
            session.reportImportFailure(error)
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
