import Foundation
import Observation
import os
import FeedHouseCore

private struct CompanionPlaybackActive: Error {}

/// Intervals for Instruments' Points of Interest track: every library operation (named after the store
/// method) and the time from asking to play until audio plays. They cost nothing unless a trace is recording.
enum PerformanceSignposts {
    static let signposter = OSSignposter(
        subsystem: Bundle.main.bundleIdentifier ?? "FeedHouse", category: .pointsOfInterest
    )
}

@MainActor
@Observable
final class LibraryStore {
    @ObservationIgnored private let database: LibraryDatabase
    @ObservationIgnored private let reader: LibraryReader
    /// The on-disk SwiftData store, or nil for an in-memory library.
    @ObservationIgnored let storeURL: URL?
    @ObservationIgnored private var submissionTail: Task<Void, Never>?
    // The library is published in slices so a screen redraws only for the slice it reads. The slices are
    // ignored by the macro and notified by hand: the database already decided what changed, so the macro's
    // own equality check on every assignment would only repeat that work on the main actor.
    @ObservationIgnored private var podcastsStorage: [StoredPodcast]
    @ObservationIgnored private var unfollowedPodcastsStorage: [FeedID: StoredPodcast]
    @ObservationIgnored private var feedSchedulesStorage: [FeedID: FeedSchedule]
    @ObservationIgnored private var episodesStorage: [StoredEpisode]
    @ObservationIgnored private var downloadsStorage: [EpisodeID: DownloadMetadata]
    @ObservationIgnored private var sessionStorage: PlaybackSessionState
    @ObservationIgnored private var recentStorage: RecentEpisodes
    /// One observable cell per episode, so reading an episode by ID observes only that episode.
    @ObservationIgnored private var entries: [EpisodeID: EpisodeEntry]
    @ObservationIgnored private var membershipRevision = 0

    var podcasts: [StoredPodcast] {
        access(keyPath: \.podcasts)
        return podcastsStorage
    }
    /// Feed check times; only diagnostics shows them.
    var feedSchedules: [FeedID: FeedSchedule] {
        access(keyPath: \.feedSchedules)
        return feedSchedulesStorage
    }
    /// Every episode in the library. Screens read episodes by ID or through `recentEpisodeIDs` instead, unless
    /// they list a whole feed or the history: this slice republishes whenever any episode changes.
    var allEpisodes: [StoredEpisode] {
        access(keyPath: \.allEpisodes)
        return episodesStorage
    }
    /// One feed's episodes: its run of `allEpisodes`, which the database keeps sorted by feed ID (`makeSnapshot`,
    /// `patchedSnapshot`). O(log n + k). Observes `allEpisodes`, so only call it outside view bodies.
    func episodes(inFeed feedID: FeedID) -> ArraySlice<StoredEpisode> {
        access(keyPath: \.allEpisodes)
        let key = feedID.rawValue
        var low = episodesStorage.startIndex
        var high = episodesStorage.endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if episodesStorage[middle].id.feedID.rawValue < key { low = middle + 1 } else { high = middle }
        }
        let start = low
        high = episodesStorage.endIndex
        while low < high {
            let middle = low + (high - low) / 2
            if episodesStorage[middle].id.feedID.rawValue <= key { low = middle + 1 } else { high = middle }
        }
        return episodesStorage[start..<low]
    }
    private var recent: RecentEpisodes {
        access(keyPath: \.recentEpisodeIDs)
        return recentStorage
    }
    /// The small pool most screens need (see `RecentEpisodes`). It changes only when membership does.
    var recentEpisodeIDs: [EpisodeID] {
        access(keyPath: \.recentEpisodeIDs)
        return recentStorage.episodeIDs
    }
    /// Each feed's counts and latest episodes; they change with the pool, so they are observed with it.
    var feedSummaries: [FeedID: FeedEpisodeSummary] {
        access(keyPath: \.recentEpisodeIDs)
        return recentStorage.summaries
    }
    /// The queue's episodes, observed with the pool so reading them doesn't observe playback progress.
    var queuedEpisodeIDs: Set<EpisodeID> {
        access(keyPath: \.recentEpisodeIDs)
        return recentStorage.queuedEpisodeIDs
    }
    var downloads: [EpisodeID: DownloadMetadata] {
        access(keyPath: \.downloads)
        return downloadsStorage
    }
    var session: PlaybackSessionState {
        access(keyPath: \.session)
        return sessionStorage
    }
    /// The whole library. Reading it observes every slice, so screens should read the slices they need.
    var snapshot: LibrarySnapshot {
        LibrarySnapshot(
            podcasts: podcasts, unfollowedPodcasts: unfollowedPodcasts, feedSchedules: feedSchedules,
            episodes: allEpisodes, downloads: downloads, session: session, recent: recent
        )
    }
    /// Bumps with every published change, so screens can cache what they derive from the library.
    @ObservationIgnored private(set) var snapshotRevision = 0
    private(set) var libraryList: LibraryListProjection
    @ObservationIgnored var onSyncNeeded: (@MainActor (GPodderSyncDomain) -> Void)?
    @ObservationIgnored var onListeningStateChanged: (@MainActor (EpisodeListeningChange) -> Void)?
    @ObservationIgnored var onCompanionListeningChanged: (@MainActor (EpisodeListeningChange) -> Void)?
    @ObservationIgnored var onNotificationsSuppressed: (@MainActor (FeedID) -> Void)?
    /// The listener unfollowed a podcast on this iPhone.
    @ObservationIgnored var onUnfollowed: (@MainActor (FeedID) -> Void)?
    /// Device-local: when follow dates began to be recorded; earlier follows have no usable date.
    static let followDatesSinceKey = "library.followDatesSince"
    /// A followed podcast's GUID changed (its feed started declaring one, or moved), keyed old → new.
    @ObservationIgnored var onPodcastGUIDsChanged: (@MainActor ([String: String]) -> Void)?

    private init(
        database: LibraryDatabase, reader: LibraryReader, storeURL: URL?, snapshot: LibrarySnapshot,
        libraryList: LibraryListProjection
    ) {
        self.database = database
        self.reader = reader
        self.storeURL = storeURL
        podcastsStorage = snapshot.podcasts
        unfollowedPodcastsStorage = snapshot.unfollowedPodcasts
        feedSchedulesStorage = snapshot.feedSchedules
        episodesStorage = snapshot.episodes
        downloadsStorage = snapshot.downloads
        sessionStorage = snapshot.session
        recentStorage = snapshot.recent
        entries = Dictionary(snapshot.episodes.map { ($0.id, EpisodeEntry($0)) }, uniquingKeysWith: { first, _ in first })
        self.libraryList = libraryList
    }

    static func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil,
        followDatesSince: Date? = nil
    ) async throws -> LibraryStore {
        let database = LibraryDatabase()
        let resolvedURL = inMemory ? nil : try storeURL ?? LibraryDatabase.defaultStoreURL()
        let initial = try await database.open(
            storeURL: resolvedURL, inMemory: inMemory, saveHook: saveHook, followDatesSince: followDatesSince)
        return LibraryStore(
            database: database,
            reader: await database.makeReader(),
            storeURL: resolvedURL,
            snapshot: initial.value,
            libraryList: initial.libraryList!
        )
    }

    // ponytail: one FIFO serializes whole transactions; chunking needs an explicit atomicity policy.
    private func submit<Value: Sendable>(
        _ name: StaticString = #function,
        validating validate: (@MainActor () throws -> Void)? = nil,
        _ operation: @escaping @Sendable (isolated LibraryDatabase) throws -> Value
    ) -> Task<Value, Error> {
        let previous = submissionTail
        let task = Task<Value, Error> {
            if let previous { await previous.value }
            try validate?()
            // One interval per store method in Instruments' Points of Interest, from the database work to the
            // published change.
            let signposter = PerformanceSignposts.signposter
            let interval = signposter.beginInterval(name)
            defer { signposter.endInterval(name, interval) }
            let result = try await database.perform(operation)
            if let changes = result.changes { apply(changes) }
            if let libraryList = result.libraryList { self.libraryList = libraryList }
            for request in result.syncRequests { onSyncNeeded?(request.domain) }
            if !result.podcastGUIDChanges.isEmpty { onPodcastGUIDsChanged?(result.podcastGUIDChanges) }
            for change in result.listeningChanges {
                onListeningStateChanged?(change)
                onCompanionListeningChanged?(change)
            }
            return result.value
        }
        submissionTail = Task { _ = await task.result }
        return task
    }

    /// Applies every changed slice in one main-actor step, so no observer sees a half-applied library.
    private func apply(_ changes: LibrarySnapshotChanges) {
        var guidChanges: [String: String] = [:]
        if let podcasts = changes.podcasts {
            guidChanges = Self.podcastGUIDChanges(from: podcastsStorage, to: podcasts)
            withMutation(keyPath: \.podcasts) { podcastsStorage = podcasts }
        }
        if let unfollowed = changes.unfollowedPodcasts {
            withMutation(keyPath: \.unfollowedPodcasts) { unfollowedPodcastsStorage = unfollowed }
        }
        if let feedSchedules = changes.feedSchedules {
            withMutation(keyPath: \.feedSchedules) { feedSchedulesStorage = feedSchedules }
        }
        if let episodes = changes.episodes {
            withMutation(keyPath: \.allEpisodes) { episodesStorage = episodes }
            applyEpisodeEntries(changed: changes.changedEpisodes, removed: changes.removedEpisodeIDs)
        }
        if let recent = changes.recent {
            withMutation(keyPath: \.recentEpisodeIDs) { recentStorage = recent }
        }
        if let downloads = changes.downloads {
            withMutation(keyPath: \.downloads) { downloadsStorage = downloads }
        }
        if let session = changes.session {
            withMutation(keyPath: \.session) { sessionStorage = session }
        }
        snapshotRevision &+= 1
        if !guidChanges.isEmpty { onPodcastGUIDsChanged?(guidChanges) }
    }

    /// Notifies only the screens showing an episode that changed, and those waiting for one that arrived.
    private func applyEpisodeEntries(changed: [StoredEpisode], removed: Set<EpisodeID>) {
        var membershipChanged = !removed.isEmpty
        for episode in changed {
            if let entry = entries[episode.id] {
                entry.episode = episode
            } else {
                entries[episode.id] = EpisodeEntry(episode)
                membershipChanged = true
            }
        }
        for id in removed {
            entries.removeValue(forKey: id)?.episode = nil
        }
        if membershipChanged {
            withMutation(keyPath: \.membershipRevision) { membershipRevision &+= 1 }
        }
    }

    static func podcastGUIDChanges(from old: [StoredPodcast], to new: [StoredPodcast]) -> [String: String] {
        let previous = Dictionary(old.map { ($0.feedID, $0.podcastGUID) }, uniquingKeysWith: { first, _ in first })
        var changes: [String: String] = [:]
        for podcast in new {
            if let guid = previous[podcast.feedID], guid != podcast.podcastGUID { changes[guid] = podcast.podcastGUID }
        }
        return changes
    }

    #if DEBUG
    /// The database work done since the last reset, after every submitted operation has finished.
    func work() async -> LibraryWork {
        await flushPersistence()
        return await database.work
    }

    func resetWork() async {
        await flushPersistence()
        await database.resetWork()
    }
    #endif

    func flushPersistence() async {
        let tail = submissionTail
        await tail?.value
    }

    func podcast(feedID: FeedID) -> StoredPodcast? {
        podcasts.first { $0.feedID == feedID }
    }

    /// Podcasts stored but not followed (unfollowed, or previewed and played), by feed.
    var unfollowedPodcasts: [FeedID: StoredPodcast] {
        access(keyPath: \.unfollowedPodcasts)
        return unfollowedPodcastsStorage
    }

    /// The podcast an episode belongs to, followed or not: for showing what plays, not for deciding what's followed.
    func storedPodcast(feedID: FeedID) -> StoredPodcast? {
        podcast(feedID: feedID) ?? unfollowedPodcasts[feedID]
    }

    func podcast(url: URL) -> StoredPodcast? {
        guard let url = FeedURLNormalizer.normalize(url) else { return nil }
        return podcasts.first { $0.requestedURL == url || $0.effectiveURL == url }
    }

    /// Observes only this episode, so a screen redraws when it changes and not when others do. A screen asking
    /// for an episode the library doesn't have yet observes membership, to update when it arrives.
    func episode(id: EpisodeID) -> StoredEpisode? {
        if let entry = entries[id] { return entry.episode }
        access(keyPath: \.membershipRevision)
        return nil
    }

    func episode(podcastURL: URL, guid: String?, enclosureURL: URL?) -> StoredEpisode? {
        guard let feedID = podcast(url: podcastURL)?.feedID else { return nil }
        let episodes = allEpisodes.filter { $0.id.feedID == feedID }
        if let guid, !guid.isEmpty,
           let episode = episodes.first(where: { $0.id.guid == guid }) {
            return episode
        }
        return enclosureURL.flatMap { enclosureURL in
            episodes.first { $0.enclosureURL == enclosureURL }
        }
    }

    /// An episode's show notes, read from the database: the library in memory leaves them out. Read at the last
    /// commit, beside the transaction queue, so a refresh in progress doesn't hold the player or a detail back.
    func episodeNotes(id: EpisodeID) async -> String? {
        try? await reader.episodeNotes(id)
    }

    /// The feed's episodes whose show notes contain `text`, ignoring case.
    func episodeIDs(in feedID: FeedID, notesContaining text: String) async -> Set<EpisodeID> {
        (try? await reader.episodeIDs(in: feedID, notesContaining: text)) ?? []
    }

    func syncAccount() async throws -> SyncAccountSnapshot? {
        try await submit { try $0.syncAccount() }.value
    }

    func removeSyncAccount() async throws {
        try await submit { try $0.removeSyncAccount() }.value
    }

    func syncDomainStatuses() async throws -> [SyncDomainStatus] {
        try await submit { try $0.syncDomainStatuses() }.value
    }

    func syncBatches(expectedGeneration: UUID) async throws -> [SyncCapturedBatch] {
        try await submit { try $0.syncBatches(expectedGeneration: expectedGeneration) }.value
    }

    func captureSyncBatch(
        domain: GPodderSyncDomain, limit: Int, expectedGeneration: UUID
    ) async throws -> SyncCapturedBatch? {
        try await submit {
            try $0.captureSyncBatch(domain: domain, limit: limit, expectedGeneration: expectedGeneration)
        }.value
    }

    func reconcileSyncBatch(batchID: UUID, expectedGeneration: UUID) async throws -> SyncCapturedBatch? {
        try await submit { try $0.reconcileSyncBatch(batchID: batchID, expectedGeneration: expectedGeneration) }.value
    }

    func markSyncBatchUncertain(batchID: UUID, expectedGeneration: UUID) async throws {
        try await submit { try $0.markSyncBatchUncertain(
            batchID: batchID, expectedGeneration: expectedGeneration
        ) }.value
    }

    func releaseSyncBatch(batchID: UUID, expectedGeneration: UUID) async throws {
        try await submit { try $0.releaseSyncBatch(
            batchID: batchID, expectedGeneration: expectedGeneration
        ) }.value
    }

    func acknowledgeSyncBatch(
        batchID: UUID, rewrites: [String: String], expectedGeneration: UUID
    ) async throws {
        try await submit { try $0.acknowledgeSyncBatch(
            batchID: batchID, rewrites: rewrites, expectedGeneration: expectedGeneration
        ) }.value
    }

    func follow(_ podcast: Podcast, at date: Date = .now) async throws -> FollowOutcome {
        try await submit { try $0.follow(podcast, at: date) }.value
    }

    /// Stores a previewed podcast without following it, so its episodes can play; returns its feed ID.
    func storePreview(_ podcast: Podcast) async throws -> FeedID {
        try await submit { try $0.storePreview(podcast) }.value
    }


    func unfollow(feedID: FeedID) async throws {
        try await submit { try $0.unfollow(feedID: feedID) }.value
        onNotificationsSuppressed?(feedID)
        onUnfollowed?(feedID)
    }

    func commitRemoteSubscriptions(
        additions: [URL], removals: [URL], cursor: Int?,
        pulledAt: Date, isFullPull: Bool = false, expectedGeneration: UUID
    ) async throws -> [FeedID] {
        try await submit { try $0.commitRemoteSubscriptions(
            additions: additions, removals: removals, cursor: cursor,
            pulledAt: pulledAt, isFullPull: isFullPull, expectedGeneration: expectedGeneration
        ) }.value
    }

    func commitRemoteEpisodeActions(
        _ actions: [GPodderEpisodeAction], cursor: Int?,
        responseServerTime: Date? = nil, pulledAt: Date, isFullPull: Bool,
        activeEpisodeID: EpisodeID?, expectedGeneration: UUID
    ) async throws {
        try await submit { try $0.commitRemoteEpisodeActions(
            actions, cursor: cursor, responseServerTime: responseServerTime, pulledAt: pulledAt,
            isFullPull: isFullPull, activeEpisodeID: activeEpisodeID, expectedGeneration: expectedGeneration
        ) }.value
    }

    func moveSession(of episodeID: EpisodeID, to position: TimeInterval) async throws {
        try await submit { try $0.moveSession(of: episodeID, to: position) }.value
    }

    func newestRemotePlay(after date: Date) async throws -> RemotePlay? {
        try await submit { try $0.newestRemotePlay(after: date) }.value
    }

    func commitSyncBaseline(
        configuration: GPodderConfiguration, generation: UUID,
        credentialKey: String, serverKindRaw: String, actionCursorSupported: Bool?,
        subscriptions: GPodderSubscriptionPullResult, actions: GPodderEpisodeActionPullResult,
        activeEpisodeID: EpisodeID?, at date: Date
    ) async throws -> SyncAccountSnapshot {
        try await submit { try $0.commitSyncBaseline(
            configuration: configuration, generation: generation, credentialKey: credentialKey,
            serverKindRaw: serverKindRaw, actionCursorSupported: actionCursorSupported,
            subscriptions: subscriptions, actions: actions, activeEpisodeID: activeEpisodeID, at: date
        ) }.value
    }

    func setCredentialKey(_ pointer: String, expectedGeneration: UUID) async throws {
        try await submit { try $0.setCredentialKey(pointer, expectedGeneration: expectedGeneration) }.value
    }

    func updateSyncAccountCapabilities(
        serverKindRaw: String, actionCursorSupported: Bool?, expectedGeneration: UUID
    ) async throws {
        try await submit { try $0.updateSyncAccountCapabilities(
            serverKindRaw: serverKindRaw, actionCursorSupported: actionCursorSupported,
            expectedGeneration: expectedGeneration
        ) }.value
    }

    func recordSyncDomainResult(
        domain: GPodderSyncDomain, at date: Date, errorCode: String?,
        errorMessage: String?, retryAt: Date?, expectedGeneration: UUID
    ) async throws {
        try await submit { try $0.recordSyncDomainResult(
            domain: domain, at: date, errorCode: errorCode, errorMessage: errorMessage,
            retryAt: retryAt, expectedGeneration: expectedGeneration
        ) }.value
    }

    func advanceExchangeDomain(expectedGeneration: UUID) async throws {
        try await submit { try $0.advanceExchangeDomain(expectedGeneration: expectedGeneration) }.value
    }

    func finishFullRepair(at date: Date, expectedGeneration: UUID) async throws {
        try await submit { try $0.finishFullRepair(at: date, expectedGeneration: expectedGeneration) }.value
    }

    func importLegacySyncState(from stateStore: GPodderStateStore) async throws {
        guard let legacy = try await stateStore.legacyImportSnapshot() else { return }
        try await submit { try $0.importLegacySyncState(legacy) }.value
        try await stateStore.removeLegacyPersistence()
    }

    func setQueue(_ episodeIDs: [EpisodeID]) async throws {
        try await submit { try $0.setQueue(episodeIDs) }.value
    }

    @discardableResult
    func enqueuePlaybackMetadata(_ metadata: PlaybackSessionMetadata) -> Task<Void, Error> {
        submit { try $0.savePlaybackMetadata(metadata) }
    }

    func selectPlaybackEpisode(_ episodeID: EpisodeID?, position: TimeInterval? = nil) async throws -> PlaybackSelection? {
        try await submit { try $0.selectPlaybackEpisode(episodeID, position: position) }.value
    }

    @discardableResult
    func enqueuePlaybackCheckpoint(
        _ checkpoint: PlaybackCheckpoint, metadata: PlaybackSessionMetadata
    ) -> Task<Void, Error> {
        submit { try $0.savePlaybackCheckpoint(checkpoint, metadata: metadata) }
    }

    func beginListeningPass(_ episodeID: EpisodeID, at date: Date) async throws -> ListeningState {
        try await submit { try $0.beginListeningPass(episodeID, at: date) }.value
    }

    func recordMediaDuration(_ duration: TimeInterval, for episodeID: EpisodeID) async throws {
        try await submit { try $0.recordMediaDuration(duration, for: episodeID) }.value
    }

    func recordDownload(episodeID: EpisodeID, relativePath: String, byteCount: Int64) async throws {
        try await submit {
            try $0.recordDownload(episodeID: episodeID, relativePath: relativePath, byteCount: byteCount)
        }.value
    }

    func removeDownload(episodeID: EpisodeID) async throws {
        try await submit { try $0.removeDownload(episodeID: episodeID) }.value
    }

    func setGeneratedChapters(_ chapters: [Chapter], origin: ChapterOrigin, for episodeID: EpisodeID) async throws {
        try await submit { try $0.setGeneratedChapters(chapters, origin: origin, for: episodeID) }.value
    }

    #if DEBUG
    func fixtureFinishAllEpisodes(of feedID: FeedID, at date: Date) async throws {
        try await submit { try $0.fixtureFinishAllEpisodes(of: feedID, at: date) }.value
    }
    #endif

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) async throws {
        try await submit { try $0.setPlayed(episodeID, isPlayed: isPlayed) }.value
    }
    /// Re-check player activity when this FIFO transaction reaches the front, not
    /// when a connectivity callback first enqueues it.
    func applyCompanionListening(
        _ update: CompanionListeningUpdate,
        activeEpisode: @escaping @MainActor () -> EpisodeID?
    ) async throws -> Bool {
        do {
            return try await submit(validating: {
                if activeEpisode() == update.episodeID { throw CompanionPlaybackActive() }
            }) {
                try $0.applyCompanionListening(update, activeEpisodeID: nil)
            }.value
        } catch is CompanionPlaybackActive {
            return false
        }
    }

    func companionCatalog(perFeed limit: Int) async throws -> CompanionCatalog {
        try await submit { try $0.companionCatalog(perFeed: limit) }.value
    }

    func companionPage(feedID: FeedID, before date: Date, limit: Int) async throws -> CompanionCatalog {
        try await submit { try $0.companionPage(feedID: feedID, before: date, limit: limit) }.value
    }

    func importCompanionCatalog(_ catalog: CompanionCatalog, activeEpisodeID: EpisodeID?) async throws {
        try await submit { try $0.importCompanionCatalog(catalog, activeEpisodeID: activeEpisodeID) }.value
    }

    /// Removes stored episodes outside `window`, except ones that are downloaded (or downloading), the current
    /// episode, queued in Up Next, `activeEpisodeID`, or started and not played. Returns how many were removed.
    @discardableResult
    func pruneEpisodes(keeping window: Set<EpisodeID>, activeEpisodeID: EpisodeID?) async throws -> Int {
        try await submit { try $0.pruneEpisodes(keeping: window, activeEpisodeID: activeEpisodeID) }.value
    }

    /// Removes episodes of podcasts that aren't followed unless the listener touched them. Returns how many.
    @discardableResult
    func purgeUnfollowed() async throws -> Int {
        try await submit { try $0.purgeUnfollowed() }.value
    }

    /// Applies artifact links announced by a FeedHouse proxy. Returns how many episodes changed.
    @discardableResult
    func applyProxyArtifacts(_ updates: [ProxyEpisodeArtifacts]) async throws -> Int {
        try await submit { try $0.applyProxyArtifacts(updates) }.value
    }

    func feedRefreshCandidates(
        now: Date, feedIDs: Set<FeedID>? = nil, force: Bool = false
    ) async throws -> [FeedRefreshCandidate] {
        try await submit { try $0.feedRefreshCandidates(
            now: now, feedIDs: feedIDs, force: force
        ) }.value
    }

    func nextFeedRefreshDate(now: Date) async throws -> Date? {
        try await submit { try $0.nextFeedRefreshDate(now: now) }.value
    }

    func beginFeedAttempt(feedID: FeedID, at date: Date, force: Bool) async throws -> Bool {
        try await submit { try $0.beginFeedAttempt(feedID: feedID, at: date, force: force) }.value
    }

    @discardableResult
    /// `notificationsEnabled` is the podcast's notification setting; the watch, which has no alerts, leaves it off.
    func commitFeedRefresh(
        feedID: FeedID, outcome: FeedRefreshCommitOutcome,
        at date: Date, alertsAuthorized: Bool, notificationsEnabled: Bool = false
    ) async throws -> FeedRefreshCommitResult {
        try await submit { try $0.commitFeedRefresh(
            feedID: feedID, outcome: outcome, at: date,
            alertsAuthorized: alertsAuthorized, notificationsEnabled: notificationsEnabled
        ) }.value
    }

    func notificationsChanged(_ enabled: Bool, for feedID: FeedID) async throws {
        try await submit { try $0.notificationsChanged(enabled, for: feedID) }.value
        if !enabled { onNotificationsSuppressed?(feedID) }
    }

    func legacyNotificationFeeds() async throws -> [FeedID] {
        try await submit { try $0.legacyNotificationFeeds() }.value
    }

    func notificationIdentifiers(for feedID: FeedID) async throws -> [String] {
        try await submit { try $0.notificationIdentifiers(for: feedID) }.value
    }

    func pendingNotificationCandidates(enabledFeeds: Set<FeedID>) async throws -> [EpisodeNotificationCandidate] {
        try await submit { try $0.pendingNotificationCandidates(enabledFeeds: enabledFeeds) }.value
    }

    func notificationEligibility(id: EpisodeID, enabledFeeds: Set<FeedID>) async throws -> Bool {
        try await submit { try $0.notificationEligibility(id: id, enabledFeeds: enabledFeeds) }.value
    }

    func markNotificationSubmitted(id: EpisodeID, enabledFeeds: Set<FeedID>) async throws -> Bool {
        try await submit { try $0.markNotificationSubmitted(id: id, enabledFeeds: enabledFeeds) }.value
    }
}

/// One episode's observable cell in `LibraryStore`.
@MainActor @Observable
private final class EpisodeEntry {
    var episode: StoredEpisode?

    init(_ episode: StoredEpisode) {
        self.episode = episode
    }
}
