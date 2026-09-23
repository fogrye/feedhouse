import Foundation
import Observation
import PodKnotCore

@MainActor
@Observable
final class LibraryStore {
    @ObservationIgnored private let database: LibraryDatabase
    @ObservationIgnored private var submissionTail: Task<Void, Never>?
    private(set) var snapshot: LibrarySnapshot
    private(set) var libraryList: LibraryListProjection
    @ObservationIgnored var onSyncNeeded: (@MainActor (GPodderSyncDomain, GPodderSyncUrgency) -> Void)?

    private init(database: LibraryDatabase, snapshot: LibrarySnapshot, libraryList: LibraryListProjection) {
        self.database = database
        self.snapshot = snapshot
        self.libraryList = libraryList
    }

    static func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil
    ) async throws -> LibraryStore {
        let database = LibraryDatabase()
        let initial = try await database.open(storeURL: storeURL, inMemory: inMemory, saveHook: saveHook)
        return LibraryStore(
            database: database,
            snapshot: initial.snapshot!,
            libraryList: initial.libraryList!
        )
    }

    // ponytail: one FIFO serializes whole transactions; chunking needs an explicit atomicity policy.
    private func submit<Value: Sendable>(
        validating validate: (@MainActor () throws -> Void)? = nil,
        _ operation: @escaping @Sendable (isolated LibraryDatabase) throws -> Value
    ) -> Task<Value, Error> {
        let previous = submissionTail
        let task = Task<Value, Error> {
            if let previous { await previous.value }
            try validate?()
            let result = try await database.perform(operation)
            if let snapshot = result.snapshot { self.snapshot = snapshot }
            if let libraryList = result.libraryList { self.libraryList = libraryList }
            for request in result.syncRequests { onSyncNeeded?(request.domain, request.urgency) }
            return result.value
        }
        submissionTail = Task { _ = await task.result }
        return task
    }

    func flushPersistence() async {
        let tail = submissionTail
        await tail?.value
    }

    func podcast(feedID: FeedID) -> StoredPodcast? {
        snapshot.podcasts.first { $0.feedID == feedID }
    }

    func podcast(url: URL) -> StoredPodcast? {
        guard let url = FeedURLNormalizer.normalize(url) else { return nil }
        return snapshot.podcasts.first { $0.requestedURL == url || $0.effectiveURL == url }
    }

    func episode(id: EpisodeID) -> StoredEpisode? {
        snapshot.episodes.first { $0.id == id }
    }

    func episode(podcastURL: URL, guid: String?, enclosureURL: URL?) -> StoredEpisode? {
        guard let feedID = podcast(url: podcastURL)?.feedID else { return nil }
        let episodes = snapshot.episodes.filter { $0.id.feedID == feedID }
        if let guid, !guid.isEmpty,
           let episode = episodes.first(where: { $0.id.guid == guid }) {
            return episode
        }
        return enclosureURL.flatMap { enclosureURL in
            episodes.first { $0.enclosureURL == enclosureURL }
        }
    }

    func syncAccount() async throws -> SyncAccountSnapshot? {
        try await submit { try $0.syncAccount() }.value
    }

    @discardableResult
    func configureSyncAccount(
        serverURL: URL,
        username: String,
        deviceID: String,
        generation: UUID = UUID()
    ) async throws -> SyncAccountSnapshot {
        try await submit {
            try $0.configureSyncAccount(
                serverURL: serverURL, username: username, deviceID: deviceID, generation: generation
            )
        }.value
    }

    func removeSyncAccount() async throws {
        try await submit { try $0.removeSyncAccount() }.value
    }

    func podcastActionCursors() async throws -> [PodcastActionCursorSnapshot] {
        try await submit { try $0.podcastActionCursors() }.value
    }

    func syncMarkers() async throws -> [GPodderSyncMarkerSnapshot] {
        try await submit { try $0.syncMarkers() }.value
    }

    func acknowledgeSyncMarkers(
        _ sent: [GPodderSyncMarkerSnapshot],
        expectedGeneration: UUID,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws {
        try await submit(validating: validate) {
            try $0.acknowledgeSyncMarkers(sent, expectedGeneration: expectedGeneration)
        }.value
    }

    func follow(_ podcast: Podcast) async throws -> FollowOutcome {
        try await submit { try $0.follow(podcast) }.value
    }

    func applyRemoteFollow(_ podcast: Podcast) async throws -> FollowOutcome {
        try await submit { try $0.applyRemoteFollow(podcast) }.value
    }

    func refreshFollowedPodcasts(fetch: (URL) async throws -> Podcast?) async {
        for storedPodcast in snapshot.podcasts {
            guard !Task.isCancelled else { return }
            do {
                if let podcast = try await fetch(storedPodcast.requestedURL) {
                    let feedID = storedPodcast.feedID
                    try await submit {
                        try $0.applyRemoteFollowIfSubscribed(podcast, feedID: feedID)
                    }.value
                }
            } catch is CancellationError {
                return
            } catch {
                continue
            }
        }
    }

    func unfollow(feedID: FeedID) async throws {
        try await submit { try $0.unfollow(feedID: feedID) }.value
    }

    func commitRemoteSubscriptions(
        additions: [URL],
        removals: [URL],
        cursor: Int,
        pulledAt: Date,
        replaceAll: Bool = false,
        preservingUnchangedMarkers: Bool = false,
        explicitlyChangedURLs: [String] = [],
        removing settledMarkers: [GPodderSyncMarkerSnapshot] = [],
        expectedGeneration: UUID,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws -> [FeedID] {
        try await submit(validating: validate) {
            try $0.commitRemoteSubscriptions(
                additions: additions, removals: removals, cursor: cursor, pulledAt: pulledAt,
                replaceAll: replaceAll, preservingUnchangedMarkers: preservingUnchangedMarkers,
                explicitlyChangedURLs: explicitlyChangedURLs, removing: settledMarkers,
                expectedGeneration: expectedGeneration
            )
        }.value
    }

    func hydrationCandidates(now: Date, feedIDs: Set<FeedID>? = nil) async throws -> [PodcastHydrationSnapshot] {
        try await submit { try $0.hydrationCandidates(now: now, feedIDs: feedIDs) }.value
    }

    func commitHydratedPodcast(
        _ podcast: Podcast,
        feedID: FeedID,
        metadata: FeedResponseMetadata,
        expectedGeneration: UUID? = nil,
        validating validate: (@MainActor () throws -> Void)? = nil
    ) async throws {
        try await submit(validating: validate) {
            try $0.commitHydratedPodcast(
                podcast, feedID: feedID, metadata: metadata, expectedGeneration: expectedGeneration
            )
        }.value
    }

    func commitFeedNotModified(
        feedID: FeedID,
        metadata: FeedResponseMetadata,
        expectedGeneration: UUID? = nil,
        validating validate: (@MainActor () throws -> Void)? = nil
    ) async throws {
        try await submit(validating: validate) {
            try $0.commitFeedNotModified(
                feedID: feedID, metadata: metadata, expectedGeneration: expectedGeneration
            )
        }.value
    }

    func commitFeedRetryAfter(
        feedID: FeedID,
        retryAfter: Date,
        expectedGeneration: UUID? = nil,
        validating validate: (@MainActor () throws -> Void)? = nil
    ) async throws {
        try await submit(validating: validate) {
            try $0.commitFeedRetryAfter(
                feedID: feedID, retryAfter: retryAfter, expectedGeneration: expectedGeneration
            )
        }.value
    }

    func commitRemoteEpisodeActions(
        _ actions: [GPodderEpisodeAction],
        cursor: Int,
        pulledAt: Date,
        isFullPull: Bool,
        activeEpisodeID: EpisodeID?,
        removing settledMarkers: [GPodderSyncMarkerSnapshot] = [],
        backfillFeedIDs: Set<FeedID> = [],
        expectedGeneration: UUID,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws {
        try await submit(validating: validate) {
            try $0.commitRemoteEpisodeActions(
                actions, cursor: cursor, pulledAt: pulledAt, isFullPull: isFullPull,
                activeEpisodeID: activeEpisodeID, removing: settledMarkers,
                backfillFeedIDs: backfillFeedIDs, expectedGeneration: expectedGeneration
            )
        }.value
    }

    func commitRemotePodcastActions(
        _ actions: [GPodderEpisodeAction],
        feedID: FeedID,
        cursor: Int,
        pulledAt: Date,
        activeEpisodeID: EpisodeID?,
        expectedGeneration: UUID,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws {
        try await submit(validating: validate) {
            try $0.commitRemotePodcastActions(
                actions, feedID: feedID, cursor: cursor, pulledAt: pulledAt,
                activeEpisodeID: activeEpisodeID, expectedGeneration: expectedGeneration
            )
        }.value
    }

    func markSyncSuccessful(
        at date: Date = .now,
        expectedGeneration: UUID,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws {
        try await submit(validating: validate) {
            try $0.markSyncSuccessful(at: date, expectedGeneration: expectedGeneration)
        }.value
    }

    func commitSyncBaseline(
        configuration: GPodderConfiguration,
        generation: UUID,
        subscriptions: GPodderSubscriptionPullResult,
        actions: GPodderEpisodeActionPullResult,
        strategy: GPodderConnectionStrategy,
        activeEpisodeID: EpisodeID?,
        at date: Date,
        validating validate: @escaping @MainActor () throws -> Void
    ) async throws -> SyncAccountSnapshot {
        try await submit(validating: validate) {
            try $0.commitSyncBaseline(
                configuration: configuration, generation: generation, subscriptions: subscriptions,
                actions: actions, strategy: strategy, activeEpisodeID: activeEpisodeID, at: date
            )
        }.value
    }

    func importLegacySyncState(from stateStore: GPodderStateStore) async throws {
        guard let legacy = try await stateStore.legacyImportSnapshot() else { return }
        try await submit { try $0.importLegacySyncState(legacy) }.value
        try await stateStore.removeLegacyPersistence()
    }

    func setQueue(_ episodeIDs: [EpisodeID]) async throws {
        try await submit { try $0.setQueue(episodeIDs) }.value
    }

    func setPlayback(current episodeID: EpisodeID?, position: TimeInterval) async throws {
        try await submit { try $0.setPlayback(current: episodeID, position: position) }.value
    }

    @discardableResult
    func enqueuePlaybackState(
        current episodeID: EpisodeID?,
        position: TimeInterval,
        queue episodeIDs: [EpisodeID],
        rate: Double,
        sleepDeadline: Date?,
        sleepEndEpisode: EpisodeID?
    ) -> Task<Void, Error> {
        submit {
            try $0.setPlaybackState(
                current: episodeID, position: position, queue: episodeIDs, rate: rate,
                sleepDeadline: sleepDeadline, sleepEndEpisode: sleepEndEpisode
            )
        }
    }

    func recordDownload(episodeID: EpisodeID, relativePath: String, byteCount: Int64) async throws {
        try await submit {
            try $0.recordDownload(episodeID: episodeID, relativePath: relativePath, byteCount: byteCount)
        }.value
    }

    func removeDownload(episodeID: EpisodeID) async throws {
        try await submit { try $0.removeDownload(episodeID: episodeID) }.value
    }

    func setDownload(episodeID: EpisodeID, metadata: DownloadMetadata?) async throws {
        try await submit { try $0.setDownload(episodeID: episodeID, metadata: metadata) }.value
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) async throws {
        try await submit { try $0.setPlayed(episodeID, isPlayed: isPlayed) }.value
    }
}
