import Foundation
import PodKnotCore
import SwiftData

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
actor LibraryDatabase {
    private var saveHook: (@Sendable () throws -> Void)?
    private var container: ModelContainer?
    private var openedContext: ModelContext?
    private var context: ModelContext { openedContext! }
    private var snapshot: LibrarySnapshot = .empty
    private var libraryList = LibraryListProjection(
        podcasts: [], latestEpisodeByFeed: [:], recentUnplayedCountByFeed: [:]
    )
    private var publishedSnapshot: LibrarySnapshot?
    private var publishedLibraryList: LibraryListProjection?
    private var syncRequests: [LibrarySyncRequest] = []

    func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil
    ) throws -> LibraryDatabaseResult<Void> {
        precondition(openedContext == nil, "LibraryDatabase can only be opened once")
        let schema = Schema(versionedSchema: SchemaV5.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(
                "Library",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        } else {
            let storeURL = try storeURL ?? FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                .appendingPathComponent("Library.store")
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            configuration = ModelConfiguration(
                "Library",
                schema: schema,
                url: storeURL,
                cloudKitDatabase: .none
            )
        }
        let container = try ModelContainer(
            for: schema,
            migrationPlan: PodKnotMigrationPlan.self,
            configurations: [configuration]
        )
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let initialSnapshot = try Self.makeSnapshot(context)
        let initialList = Self.makeLibraryList(initialSnapshot)
        self.container = container
        openedContext = context
        self.saveHook = saveHook
        snapshot = initialSnapshot
        libraryList = initialList
        return LibraryDatabaseResult(
            value: (),
            snapshot: initialSnapshot,
            libraryList: initialList,
            syncRequests: []
        )
    }

    // ponytail: whole transactions serialize here; split only with an explicit atomicity policy.
    func perform<Value: Sendable>(
        _ operation: @Sendable (isolated LibraryDatabase) throws -> Value
    ) throws -> LibraryDatabaseResult<Value> {
        precondition(openedContext != nil, "Open the library before submitting work")
        publishedSnapshot = nil
        publishedLibraryList = nil
        syncRequests.removeAll(keepingCapacity: true)
        do {
            let value = try operation(self)
            let result = LibraryDatabaseResult(
                value: value,
                snapshot: publishedSnapshot,
                libraryList: publishedLibraryList,
                syncRequests: syncRequests
            )
            publishedSnapshot = nil
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            return result
        } catch {
            context.rollback()
            publishedSnapshot = nil
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            throw error
        }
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

    func syncAccount() throws -> SyncAccountSnapshot? {
        try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first.flatMap(Self.syncAccountSnapshot)
    }

    @discardableResult
    func configureSyncAccount(
        serverURL: URL,
        username: String,
        deviceID: String,
        generation: UUID = UUID()
    ) throws -> SyncAccountSnapshot {
        for account in try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()) {
            context.delete(account)
        }
        try deleteAccountScopedSyncRows()
        let account = StoredSyncAccountRecord(
            generation: generation,
            serverURL: serverURL.absoluteString,
            username: username,
            deviceID: deviceID
        )
        context.insert(account)
        try saveAndPublish(publishSnapshot: false)
        return Self.syncAccountSnapshot(account)!
    }

    func removeSyncAccount() throws {
        for account in try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()) {
            context.delete(account)
        }
        try deleteAccountScopedSyncRows()
        try saveAndPublish(publishSnapshot: false)
    }

    func podcastActionCursors() throws -> [PodcastActionCursorSnapshot] {
        try context.fetch(FetchDescriptor<StoredPodcastActionCursorRecord>())
            .sorted { ($0.generation, $0.feedID) < ($1.generation, $1.feedID) }
            .compactMap {
                guard let generation = UUID(uuidString: $0.generation) else { return nil }
                return PodcastActionCursorSnapshot(
                    generation: generation,
                    feedID: FeedID(rawValue: $0.feedID),
                    cursor: $0.cursor,
                    lastPulledAt: $0.lastPulledAt
                )
            }
    }

    func syncMarkers() throws -> [GPodderSyncMarkerSnapshot] {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation)
        else {
            return []
        }
        let markers = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
            .filter { $0.generation == account.generation }
            .sorted { ($0.domainRaw, $0.entityID) < ($1.domainRaw, $1.entityID) }
        guard !markers.isEmpty else { return [] }
        let podcasts = markers.contains { $0.domainRaw == GPodderSyncDomain.subscriptions.rawValue }
            ? Dictionary(uniqueKeysWithValues: try context
                .fetch(FetchDescriptor<StoredPodcastRecord>())
                .map { ($0.feedID, $0) })
            : [:]
        let episodes = markers.contains { $0.domainRaw == GPodderSyncDomain.playback.rawValue }
            ? Dictionary(uniqueKeysWithValues: try context
                .fetch(FetchDescriptor<StoredEpisodeRecord>())
                .map { ($0.stableID, $0) })
            : [:]
        return markers
            .compactMap { marker in
                guard let domain = GPodderSyncDomain(rawValue: marker.domainRaw) else { return nil }
                let payload: GPodderSyncPayload
                switch domain {
                case .subscriptions:
                    guard let podcast = podcasts[marker.entityID],
                          let url = URL(string: podcast.requestedURL)
                    else { return nil }
                    payload = .subscription(url: url, isSubscribed: podcast.isSubscribed)
                case .playback:
                    guard let episode = episodes[marker.entityID],
                          let action = episodeMutation(for: episode, action: "play", at: marker.modifiedAt)
                    else { return nil }
                    payload = .playback(action)
                }
                return GPodderSyncMarkerSnapshot(
                    markerKey: marker.markerIdentifier,
                    generation: generation,
                    domain: domain,
                    entityID: marker.entityID,
                    modifiedAt: marker.modifiedAt,
                    payload: payload
                )
            }
    }

    private func requireGeneration(_ expectedGeneration: UUID) throws {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard account.generation == expectedGeneration.uuidString else {
            throw CancellationError()
        }
    }

    func acknowledgeSyncMarkers(_ sent: [GPodderSyncMarkerSnapshot], expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        try removeMatchingMarkers(sent)
        try saveAndPublish(publishSnapshot: false)
    }

    func follow(_ podcast: Podcast) throws -> FollowOutcome {
        try follow(podcast, recordingSyncMarker: true)
    }

    func applyRemoteFollow(_ podcast: Podcast) throws -> FollowOutcome {
        try follow(podcast, recordingSyncMarker: false)
    }
    func applyRemoteFollowIfSubscribed(_ podcast: Podcast, feedID: FeedID) throws {
        let feedKey = feedID.rawValue
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.feedID == feedKey }
        )).first, record.isSubscribed else { return }
        _ = try applyRemoteFollow(podcast)
    }


    func unfollow(feedID: FeedID) throws {
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == feedID.rawValue
        }) else {
            return
        }

        record.isSubscribed = false
        let syncNeeded = try upsertSyncMarker(domain: .subscriptions, entityID: record.feedID)
        try saveAndPublish(publishLibraryList: true)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .subscriptions, urgency: .immediate))
        }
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
        expectedGeneration: UUID
    ) throws -> [FeedID] {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation)
        else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard generation == expectedGeneration else { throw CancellationError() }
        do {
            let normalizedAdditions = Set(additions.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
            let normalizedRemovals = Set(removals.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
            let explicitChanges = Set(
                explicitlyChangedURLs.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString)
            )
            let markerIDsToPreserve = preservingUnchangedMarkers
                ? Set(try syncMarkers()
                    .filter { $0.generation == generation && $0.domain == .subscriptions }
                    .map(\.entityID))
                : []
            func preservesLocalIntent(for podcast: StoredPodcastRecord) -> Bool {
                markerIDsToPreserve.contains(podcast.feedID)
                    && !explicitChanges.contains(podcast.requestedURL)
                    && !explicitChanges.contains(podcast.effectiveURL)
                    && !normalizedRemovals.contains(podcast.requestedURL)
                    && !normalizedRemovals.contains(podcast.effectiveURL)
            }
            let podcasts = replaceAll ? try context.fetch(FetchDescriptor<StoredPodcastRecord>()) : []
            if replaceAll {
                for podcast in podcasts where !preservesLocalIntent(for: podcast) {
                    podcast.isSubscribed = normalizedAdditions.contains(podcast.requestedURL)
                        || normalizedAdditions.contains(podcast.effectiveURL)
                    try removeMarker(domain: .subscriptions, entityID: podcast.feedID)
                }
            }
            var hydration = [FeedID]()
            for rawURL in normalizedAdditions {
                guard let url = URL(string: rawURL) else { continue }
                let record = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
                if !preservesLocalIntent(for: record) {
                    record.isSubscribed = true
                    try removeMarker(domain: .subscriptions, entityID: record.feedID)
                }
                ensurePodcastCursor(generation: generation, feedID: record.feedID)
                if record.isSubscribed,
                   record.cacheExpiration.map({ $0 <= pulledAt }) ?? true,
                   record.retryAfter.map({ $0 <= pulledAt }) ?? true {
                    hydration.append(FeedID(rawValue: record.feedID))
                }
            }
            for rawURL in normalizedRemovals {
                guard let url = URL(string: rawURL),
                      let record = try podcastRecord(matching: url)
                else { continue }
                record.isSubscribed = false
                try removeMarker(domain: .subscriptions, entityID: record.feedID)
            }
            account.subscriptionCursor = max(account.subscriptionCursor, cursor)
            account.subscriptionLastPulledAt = pulledAt
            try removeMatchingMarkers(settledMarkers)
            try saveAndPublish(publishSnapshot: replaceAll
                || !normalizedAdditions.isEmpty || !normalizedRemovals.isEmpty,
                publishLibraryList: true)
            return hydration
        } catch {
            rollbackChanges()
            throw error
        }
    }

    func hydrationCandidates(now: Date, feedIDs: Set<FeedID>? = nil) throws -> [PodcastHydrationSnapshot] {
        try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .filter { record in
                record.isSubscribed
                    && (feedIDs == nil || feedIDs!.contains(FeedID(rawValue: record.feedID)))
                    && (record.cacheExpiration.map { $0 <= now } ?? true)
                    && (record.retryAfter.map { $0 <= now } ?? true)
            }
            .compactMap { record in
                guard let url = URL(string: record.requestedURL) else { return nil }
                return PodcastHydrationSnapshot(
                    feedID: FeedID(rawValue: record.feedID),
                    url: url,
                    validators: FeedRequestValidators(etag: record.etag, lastModified: record.lastModified)
                )
            }
    }

    func commitHydratedPodcast(
        _ podcast: Podcast,
        feedID: FeedID,
        metadata: FeedResponseMetadata,
        expectedGeneration: UUID? = nil
    ) throws {
        if let expectedGeneration { try requireGeneration(expectedGeneration) }
        let feedKey = feedID.rawValue
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.feedID == feedKey }
        )).first,
              let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }
        record.requestedURL = requestedURL.absoluteString
        record.effectiveURL = effectiveURL.absoluteString
        record.title = podcast.title
        record.author = podcast.author
        record.podcastDescription = podcast.description
        record.artworkURL = podcast.artworkURL?.absoluteString
        record.websiteURL = podcast.websiteURL?.absoluteString
        record.categoriesData = try JSONEncoder().encode(podcast.categories)
        record.copyright = podcast.copyright
        updateFeedMetadata(record, metadata: metadata)
        let updatedRecords = try upsert(podcast.episodes, feedID: record.feedID)
        guard let podcastIndex = snapshot.podcasts.firstIndex(where: { $0.feedID == feedID }) else {
            try saveAndPublish(publishLibraryList: true)
            return
        }
        var podcasts = snapshot.podcasts
        podcasts[podcastIndex] = Self.storedPodcast(record)
        var episodes = snapshot.episodes.filter { $0.id.feedID != feedID }
        let insertionIndex = episodes.firstIndex { $0.id.feedID.rawValue > feedID.rawValue } ?? episodes.count
        episodes.insert(contentsOf: Self.storedEpisodes(from: updatedRecords), at: insertionIndex)
        try saveAndPublish(updatedSnapshot: LibrarySnapshot(
            podcasts: podcasts,
            episodes: episodes,
            current: snapshot.current,
            position: snapshot.position,
            queue: snapshot.queue,
            downloads: snapshot.downloads,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        ), publishLibraryList: true)
    }

    func commitFeedNotModified(
        feedID: FeedID,
        metadata: FeedResponseMetadata,
        expectedGeneration: UUID? = nil
    ) throws {
        if let expectedGeneration { try requireGeneration(expectedGeneration) }
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .first(where: { $0.feedID == feedID.rawValue })
        else { return }
        updateFeedMetadata(record, metadata: metadata)
        try saveAndPublish(publishSnapshot: false)
    }
    func commitFeedRetryAfter(
        feedID: FeedID,
        retryAfter: Date,
        expectedGeneration: UUID? = nil
    ) throws {
        if let expectedGeneration { try requireGeneration(expectedGeneration) }
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .first(where: { $0.feedID == feedID.rawValue })
        else { return }
        record.retryAfter = retryAfter
        try saveAndPublish(publishSnapshot: false)
    }

    func commitRemoteEpisodeActions(
        _ actions: [GPodderEpisodeAction],
        cursor: Int,
        pulledAt: Date,
        isFullPull: Bool,
        activeEpisodeID: EpisodeID?,
        removing settledMarkers: [GPodderSyncMarkerSnapshot] = [],
        backfillFeedIDs: Set<FeedID> = [],
        expectedGeneration: UUID
    ) throws {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation)
        else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard generation == expectedGeneration else { throw CancellationError() }
        do {
            let changes = try applyRemoteEpisodeActionsWithoutSaving(
                GPodderReconciler.latestServerActions(actions),
                activeEpisodeID: activeEpisodeID
            )
            account.actionCursor = max(account.actionCursor, cursor)
            account.actionLastPulledAt = pulledAt
            if isFullPull {
                account.lastFullActionPull = pulledAt
            }
            if isFullPull {
                for feedID in backfillFeedIDs {
                    let podcastCursor = ensurePodcastCursor(generation: generation, feedID: feedID.rawValue)
                    podcastCursor.cursor = max(podcastCursor.cursor, cursor)
                    podcastCursor.lastPulledAt = pulledAt
                }
            }
            try removeMatchingMarkers(settledMarkers)
            try saveAndPublish(
                publishSnapshot: !changes.episodes.isEmpty || changes.position != nil,
                updatedSnapshot: remoteActionSnapshot(for: changes),
                publishLibraryList: !changes.episodes.isEmpty
            )
        } catch {
            rollbackChanges()
            throw error
        }
    }

    func commitRemotePodcastActions(
        _ actions: [GPodderEpisodeAction],
        feedID: FeedID,
        cursor: Int,
        pulledAt: Date,
        activeEpisodeID: EpisodeID?,
        expectedGeneration: UUID
    ) throws {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation)
        else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard generation == expectedGeneration else { throw CancellationError() }
        do {
            let changes = try applyRemoteEpisodeActionsWithoutSaving(
                GPodderReconciler.latestServerActions(actions),
                activeEpisodeID: activeEpisodeID
            )
            let record = ensurePodcastCursor(generation: generation, feedID: feedID.rawValue)
            record.cursor = max(record.cursor, cursor)
            record.lastPulledAt = pulledAt
            try saveAndPublish(
                publishSnapshot: !changes.episodes.isEmpty || changes.position != nil,
                updatedSnapshot: remoteActionSnapshot(for: changes),
                publishLibraryList: !changes.episodes.isEmpty
            )
        } catch {
            rollbackChanges()
            throw error
        }
    }

    func markSyncSuccessful(at date: Date = .now, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        account.lastSuccessfulSync = date
        try saveAndPublish(publishSnapshot: false)
    }

    func commitSyncBaseline(
        configuration: GPodderConfiguration,
        generation: UUID,
        subscriptions: GPodderSubscriptionPullResult,
        actions: GPodderEpisodeActionPullResult,
        strategy: GPodderConnectionStrategy,
        activeEpisodeID: EpisodeID?,
        at date: Date
    ) throws -> SyncAccountSnapshot {
        do {
            let serverURLs = Set(subscriptions.add.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
            let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            let serverActions = GPodderReconciler.latestServerActions(actions.actions)
            let actionLookup = try remoteEpisodeActionLookup()
            let serverEpisodeKeys = Set(serverActions.compactMap { action -> String? in
                guard let url = FeedURLNormalizer.normalize(action.podcast),
                      let podcast = actionLookup.podcastsByURL[url.absoluteString]
                else { return nil }
                return remoteEpisodeRecord(for: action, podcast: podcast, lookup: actionLookup)?.stableID
            })

            for account in try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()) {
                context.delete(account)
            }
            try deleteAccountScopedSyncRows()
            let account = StoredSyncAccountRecord(
                generation: generation,
                serverURL: configuration.serverURL.absoluteString,
                username: configuration.username,
                deviceID: configuration.deviceID,
                subscriptionCursor: subscriptions.timestamp,
                actionCursor: actions.serverTimestamp ?? 0,
                subscriptionLastPulledAt: date,
                actionLastPulledAt: date,
                lastFullActionPull: date,
                lastSuccessfulSync: date
            )
            context.insert(account)

            for podcast in podcasts {
                let isOnServer = serverURLs.contains(podcast.requestedURL)
                    || serverURLs.contains(podcast.effectiveURL)
                switch strategy {
                case .useServer:
                    podcast.isSubscribed = isOnServer
                case .merge:
                    if podcast.isSubscribed && !isOnServer {
                        try upsertSyncMarker(
                            domain: .subscriptions,
                            entityID: podcast.feedID,
                            modifiedAt: date,
                            advancing: false
                        )
                    }
                    podcast.isSubscribed = podcast.isSubscribed || isOnServer
                }
            }
            for rawURL in serverURLs {
                guard let url = URL(string: rawURL) else { continue }
                let podcast = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
                podcast.isSubscribed = true
                ensurePodcastCursor(generation: generation, feedID: podcast.feedID)
            }

            if strategy == .useServer {
                let playback = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first
                for episode in try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                where !serverEpisodeKeys.contains(episode.stableID) {
                    if Self.episodeID(episode) == activeEpisodeID {
                        try upsertSyncMarker(
                            domain: .playback,
                            entityID: episode.stableID,
                            modifiedAt: date,
                            advancing: false
                        )
                    } else {
                        episode.progress = 0
                        if playback?.currentEpisodeKey == episode.stableID {
                            playback?.position = 0
                        }
                    }
                }
            } else {
                for episode in try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                where episode.progress > 0 && !serverEpisodeKeys.contains(episode.stableID) {
                    try upsertSyncMarker(
                        domain: .playback,
                        entityID: episode.stableID,
                        modifiedAt: date,
                        advancing: false
                    )
                }
            }
            _ = try applyRemoteEpisodeActionsWithoutSaving(serverActions, activeEpisodeID: activeEpisodeID)
            try saveAndPublish(publishLibraryList: true)
            return Self.syncAccountSnapshot(account)!
        } catch {
            rollbackChanges()
            throw error
        }
    }

    func importLegacySyncState(_ legacy: GPodderLegacyImportSnapshot) throws {
        do {
            let existing = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first
            if let existing,
               existing.serverURL != legacy.serverURL.absoluteString
                || existing.username != legacy.username
                || existing.deviceID != legacy.deviceID {
                return
            }
            let account = existing ?? StoredSyncAccountRecord(
                generation: UUID(),
                serverURL: legacy.serverURL.absoluteString,
                username: legacy.username,
                deviceID: legacy.deviceID
            )
            if existing == nil {
                context.insert(account)
            }
            account.subscriptionCursor = legacy.replaySubscriptions
                ? 0
                : max(account.subscriptionCursor, legacy.subscriptionCursor)
            account.actionCursor = legacy.replayActions
                ? 0
                : max(account.actionCursor, legacy.actionCursor)
            if legacy.replaySubscriptions {
                account.subscriptionLastPulledAt = nil
            }
            if legacy.replayActions {
                account.actionLastPulledAt = nil
                account.lastFullActionPull = nil
            }
            if let successful = legacy.lastSuccessfulSync {
                account.lastSuccessfulSync = max(account.lastSuccessfulSync ?? successful, successful)
            }
            for podcastURL in legacy.subscriptionURLs {
                guard let url = FeedURLNormalizer.normalize(podcastURL),
                      let podcast = try podcastRecord(matching: url)
                else { continue }
                try upsertSyncMarker(
                    domain: .subscriptions,
                    entityID: podcast.feedID,
                    modifiedAt: .distantPast,
                    advancing: false
                )
            }
            for action in legacy.episodeActions {
                guard let podcastURL = FeedURLNormalizer.normalize(action.podcast),
                      let podcast = try podcastRecord(matching: podcastURL)
                else { continue }
                let lookup = try remoteEpisodeActionLookup()
                guard let episode = remoteEpisodeRecord(for: action, podcast: podcast, lookup: lookup) else {
                    continue
                }
                try upsertSyncMarker(
                    domain: .playback,
                    entityID: episode.stableID,
                    modifiedAt: Date(timeIntervalSince1970: TimeInterval(action.timestamp)),
                    advancing: false
                )
            }
            try saveAndPublish(publishSnapshot: false)
        } catch {
            rollbackChanges()
            throw error
        }
    }

    private func applyRemoteEpisodeActionsWithoutSaving(
        _ actions: [GPodderEpisodeAction],
        activeEpisodeID: EpisodeID?
    ) throws -> (episodes: [StoredEpisodeRecord], position: TimeInterval?) {
        guard !actions.isEmpty else { return ([], nil) }
        let lookup = try remoteEpisodeActionLookup()
        var actionsByRecord: [String: GPodderEpisodeAction] = [:]
        for action in actions {
            guard let podcastURL = FeedURLNormalizer.normalize(action.podcast),
                  let podcast = lookup.podcastsByURL[podcastURL.absoluteString],
                  let record = remoteEpisodeRecord(for: action, podcast: podcast, lookup: lookup)
            else {
                continue
            }
            if let existing = actionsByRecord[record.stableID],
               !Self.remoteActionPrecedes(action, existing) {
                continue
            }
            actionsByRecord[record.stableID] = action
        }

        let playback = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first
        var changedEpisodes: [StoredEpisodeRecord] = []
        var positionChanged = false
        for (stableID, action) in actionsByRecord {
            guard let record = lookup.recordsByID[stableID] else { continue }
            if Self.episodeID(record) == activeEpisodeID {
                try upsertSyncMarker(
                    domain: .playback,
                    entityID: record.stableID,
                    advancing: false
                )
                continue
            }
            let change = applyRemoteAction(action, record: record, playback: playback)
            if change.episodeChanged {
                changedEpisodes.append(record)
            }
            positionChanged = positionChanged || change.positionChanged
            try removeMarker(domain: .playback, entityID: record.stableID)
        }
        return (changedEpisodes, positionChanged ? playback?.position : nil)
    }

    private func remoteActionSnapshot(
        for changes: (episodes: [StoredEpisodeRecord], position: TimeInterval?)
    ) -> LibrarySnapshot? {
        guard !changes.episodes.isEmpty || changes.position != nil else { return nil }
        var indicesByID: [EpisodeID: Int] = [:]
        for (index, episode) in snapshot.episodes.enumerated() where indicesByID[episode.id] == nil {
            indicesByID[episode.id] = index
        }
        guard changes.episodes.allSatisfy({ indicesByID[Self.episodeID($0)] != nil }) else {
            return nil // The database has an episode absent from the snapshot; rebuild before saving.
        }
        var episodes = snapshot.episodes
        for episode in Self.storedEpisodes(from: changes.episodes) {
            episodes[indicesByID[episode.id]!] = episode
        }
        return LibrarySnapshot(
            podcasts: snapshot.podcasts,
            episodes: episodes,
            current: snapshot.current,
            position: changes.position ?? snapshot.position,
            queue: snapshot.queue,
            downloads: snapshot.downloads,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }

    private struct RemoteEpisodeActionLookup {
        let podcastsByURL: [String: StoredPodcastRecord]
        let recordsByID: [String: StoredEpisodeRecord]
        let recordsByFeedAndEnclosure: [String: [String: StoredEpisodeRecord]]
    }

    private func remoteEpisodeActionLookup() throws -> RemoteEpisodeActionLookup {
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let recordsByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.stableID, $0) })
        var podcastsByURL: [String: StoredPodcastRecord] = [:]
        var recordsByFeedAndEnclosure: [String: [String: StoredEpisodeRecord]] = [:]

        for podcast in podcasts {
            if podcastsByURL[podcast.requestedURL] == nil {
                podcastsByURL[podcast.requestedURL] = podcast
            }
            if podcastsByURL[podcast.effectiveURL] == nil {
                podcastsByURL[podcast.effectiveURL] = podcast
            }
        }
        for record in episodes where recordsByFeedAndEnclosure[record.feedID]?[record.enclosureURL] == nil {
            recordsByFeedAndEnclosure[record.feedID, default: [:]][record.enclosureURL] = record
        }

        return RemoteEpisodeActionLookup(
            podcastsByURL: podcastsByURL,
            recordsByID: recordsByID,
            recordsByFeedAndEnclosure: recordsByFeedAndEnclosure
        )
    }

    private func applyRemoteAction(
        _ action: GPodderEpisodeAction,
        record: StoredEpisodeRecord,
        playback: StoredPlaybackRecord?
    ) -> (episodeChanged: Bool, positionChanged: Bool) {
        var episodeChanged = false
        if action.action == "play",
           let total = action.total,
           total > 0 {
            let duration = TimeInterval(total)
            let position = TimeInterval(action.position ?? total)
            if ProgressRules.isComplete(position: position, duration: duration),
               !ProgressRules.hasKnownDuration(record.duration) {
                record.duration = duration
                episodeChanged = true
            }
        }
        guard let progress = remoteEpisodeProgress(for: action, record: record) else {
            return (episodeChanged, false)
        }

        if record.progress != progress {
            record.progress = progress
            episodeChanged = true
        }
        if let playback,
           playback.currentEpisodeKey == record.stableID,
           playback.position != progress {
            playback.position = progress
            return (episodeChanged, true)
        }
        return (episodeChanged, false)
    }

    private func remoteEpisodeRecord(
        for action: GPodderEpisodeAction,
        podcast: StoredPodcastRecord,
        lookup: RemoteEpisodeActionLookup
    ) -> StoredEpisodeRecord? {
        if let guid = action.guid, !guid.isEmpty {
            let id = EpisodeID(feedID: FeedID(rawValue: podcast.feedID), guid: guid)
            if let record = lookup.recordsByID[Self.episodeIDString(id)] {
                return record
            }
        }

        guard let enclosureURL = URL(string: action.episode) else { return nil }
        return lookup.recordsByFeedAndEnclosure[podcast.feedID]?[enclosureURL.absoluteString]
    }

    private static func remoteActionPrecedes(
        _ lhs: GPodderEpisodeAction,
        _ rhs: GPodderEpisodeAction
    ) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        let lhsIsComplete = remoteActionIsComplete(lhs)
        if lhsIsComplete != remoteActionIsComplete(rhs) {
            return lhsIsComplete
        }
        let lhsPosition = lhs.position ?? 0
        let rhsPosition = rhs.position ?? 0
        if lhsPosition != rhsPosition {
            return lhsPosition > rhsPosition
        }
        return remoteActionIdentifier(lhs) < remoteActionIdentifier(rhs)
    }

    private static func remoteActionIsComplete(_ action: GPodderEpisodeAction) -> Bool {
        guard action.action == "play",
              let total = action.total,
              total > 0
        else {
            return false
        }
        return ProgressRules.isComplete(
            position: TimeInterval(action.position ?? 0),
            duration: TimeInterval(total)
        )
    }

    private static func remoteActionIdentifier(_ action: GPodderEpisodeAction) -> String {
        [
            action.podcast,
            action.guid ?? "",
            action.episode,
            action.action,
            String(action.position ?? 0),
            String(action.started ?? 0),
            String(action.total ?? 0),
            action.device ?? ""
        ].joined(separator: "\u{1F}")
    }

    private func remoteEpisodeProgress(
        for action: GPodderEpisodeAction,
        record: StoredEpisodeRecord
    ) -> TimeInterval? {
        switch action.action.lowercased() {
        case "new":
            return 0
        case "play":
            let position = action.position.map(TimeInterval.init)
                ?? action.total.map(TimeInterval.init)
                ?? record.duration
                ?? 0
            if let remoteDuration = action.total.map(TimeInterval.init),
               ProgressRules.isComplete(position: position, duration: remoteDuration),
               let localDuration = record.duration {
                return localDuration
            }
            return ProgressRules.clampedPosition(position, duration: record.duration)
        default:
            return nil
        }
    }

    private struct FollowRecordResult {
        let record: StoredPodcastRecord
        let outcome: FollowOutcome
    }

    private func followRecord(
        for podcast: Podcast,
        requestedURL: URL,
        effectiveURL: URL,
        matching aliases: Set<String>,
        in podcasts: [StoredPodcastRecord]
    ) -> FollowRecordResult {
        if let existing = podcasts.first(where: {
            aliases.contains($0.requestedURL) || aliases.contains($0.effectiveURL)
        }) {
            if existing.isSubscribed {
                return FollowRecordResult(
                    record: existing,
                    outcome: .alreadyFollowing(FeedID(rawValue: existing.feedID))
                )
            }
            existing.isSubscribed = true
            return FollowRecordResult(
                record: existing,
                outcome: .followed(FeedID(rawValue: existing.feedID))
            )
        }

        let record = StoredPodcastRecord(
            feedID: UUID().uuidString.lowercased(),
            requestedURL: requestedURL.absoluteString,
            effectiveURL: effectiveURL.absoluteString,
            title: podcast.title,
            author: podcast.author,
            podcastDescription: podcast.description,
            artworkURL: podcast.artworkURL?.absoluteString,
            followedOrder: (podcasts.map(\.followedOrder).max() ?? -1) + 1,
            isSubscribed: true
        )
        context.insert(record)
        return FollowRecordResult(
            record: record,
            outcome: .followed(FeedID(rawValue: record.feedID))
        )
    }

    private func follow(_ podcast: Podcast, recordingSyncMarker: Bool) throws -> FollowOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }

        let aliases = Set([requestedURL.absoluteString, effectiveURL.absoluteString])
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let follow = followRecord(
            for: podcast,
            requestedURL: requestedURL,
            effectiveURL: effectiveURL,
            matching: aliases,
            in: podcasts
        )
        let record = follow.record
        record.title = podcast.title
        record.author = podcast.author
        record.podcastDescription = podcast.description
        record.artworkURL = podcast.artworkURL?.absoluteString
        record.websiteURL = podcast.websiteURL?.absoluteString
        record.categoriesData = try JSONEncoder().encode(podcast.categories)
        record.copyright = podcast.copyright
        try upsert(podcast.episodes, feedID: record.feedID)
        let syncNeeded: Bool
        if recordingSyncMarker, case .followed = follow.outcome {
            syncNeeded = try upsertSyncMarker(domain: .subscriptions, entityID: record.feedID)
        } else {
            syncNeeded = false
        }
        try saveAndPublish(publishLibraryList: true)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .subscriptions, urgency: .immediate))
        }
        return follow.outcome
    }

    func setQueue(_ episodeIDs: [EpisodeID]) throws {
        try setPlaybackState(
            current: snapshot.current,
            position: snapshot.position,
            queue: episodeIDs,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }

    func setPlayback(current episodeID: EpisodeID?, position: TimeInterval) throws {
        try setPlaybackState(
            current: episodeID,
            position: position,
            queue: snapshot.queue,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }

    // swiftlint:disable:next function_parameter_count cyclomatic_complexity function_body_length
    func setPlaybackState(
        current episodeID: EpisodeID?,
        position: TimeInterval,
        queue episodeIDs: [EpisodeID],
        rate: Double,
        sleepDeadline: Date?,
        sleepEndEpisode: EpisodeID?
    ) throws {
        let queue = QueueState(current: episodeID, upcoming: episodeIDs).upcoming
        let queueChanged = queue != snapshot.queue
        let records = queueChanged ? try context.fetch(FetchDescriptor<StoredEpisodeRecord>()) : []
        let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let currentKey = episodeID.map(Self.episodeIDString)
        let currentRecord: StoredEpisodeRecord?
        if let currentKey {
            currentRecord = queueChanged
                ? recordsByID[currentKey]
                : try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
                    predicate: #Predicate { $0.stableID == currentKey }
                )).first
        } else {
            currentRecord = nil
        }
        if let episodeID, currentRecord == nil {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }
        if let sleepEndEpisode,
           queueChanged
                ? recordsByID[Self.episodeIDString(sleepEndEpisode)] == nil
                : !snapshot.episodes.contains(where: { $0.id == sleepEndEpisode }) {
            throw LibraryStoreError.unknownEpisode(sleepEndEpisode)
        }

        if queueChanged {
            for episodeID in queue where recordsByID[Self.episodeIDString(episodeID)] == nil {
                throw LibraryStoreError.unknownEpisode(episodeID)
            }
            let positions = Dictionary(uniqueKeysWithValues: queue.enumerated().map {
                (Self.episodeIDString($0.element), $0.offset)
            })
            for record in records {
                let position = positions[record.stableID]
                if record.queuePosition != position {
                    record.queuePosition = position
                }
            }
        }

        let playbacks = try context.fetch(FetchDescriptor<StoredPlaybackRecord>())
        let playback = playbacks.first ?? StoredPlaybackRecord()
        if playbacks.isEmpty {
            context.insert(playback)
        }
        let normalized = currentRecord.map {
            ProgressRules.clampedPosition(position, duration: $0.duration)
        } ?? ProgressRules.clampedPosition(position, duration: nil)
        playback.currentEpisodeKey = currentKey
        playback.position = normalized
        playback.rate = rate.isFinite && rate > 0 ? rate : 1
        playback.sleepDeadline = sleepDeadline
        playback.sleepEndEpisodeKey = sleepEndEpisode.map(Self.episodeIDString)
        let playbackChanged = currentRecord != nil
            && (episodeID != snapshot.current || normalized != snapshot.position)
        let crossedUnplayedBoundary = currentRecord.map { ($0.progress == 0) != (normalized == 0) } ?? false
        if playbackChanged {
            currentRecord?.lastListenedAt = Date()
        }
        if currentRecord?.progress != normalized {
            currentRecord?.progress = normalized
        }
        let recordsSyncMutation = playbackChanged
        let syncNeeded: Bool
        if recordsSyncMutation, let currentRecord {
            syncNeeded = try upsertSyncMarker(domain: .playback, entityID: currentRecord.stableID)
        } else {
            syncNeeded = false
        }
        var episodes = snapshot.episodes
        if let currentRecord, let index = episodes.firstIndex(where: { $0.id == episodeID }) {
            let published = episodes[index]
            let changedMinute = Int(published.progress / 60) != Int(normalized / 60)
            let changedCompletion = ProgressRules.isComplete(
                position: published.progress,
                duration: published.duration
            ) != ProgressRules.isComplete(position: normalized, duration: currentRecord.duration)
            let shouldRefreshEpisode = episodeID != snapshot.current
                || crossedUnplayedBoundary
                || changedMinute
                || changedCompletion
            if shouldRefreshEpisode,
               published.progress != normalized
                || published.lastListenedAt != currentRecord.lastListenedAt {
                episodes[index] = Self.storedEpisodes(from: [currentRecord])[0]
            }
        }
        try saveAndPublish(updatedSnapshot: LibrarySnapshot(
            podcasts: snapshot.podcasts,
            episodes: episodes,
            current: episodeID,
            position: normalized,
            queue: queue,
            downloads: snapshot.downloads,
            rate: playback.rate,
            sleepDeadline: sleepDeadline,
            sleepEndEpisode: sleepEndEpisode
        ), publishLibraryList: crossedUnplayedBoundary)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .playback, urgency: .deferred))
        }
    }

    func recordDownload(episodeID: EpisodeID, relativePath: String, byteCount: Int64) throws {
        try setDownload(
            episodeID: episodeID,
            metadata: DownloadMetadata(relativePath: relativePath, byteCount: byteCount)
        )
    }

    func removeDownload(episodeID: EpisodeID) throws {
        try setDownload(episodeID: episodeID, metadata: nil)
    }

    func setDownload(episodeID: EpisodeID, metadata: DownloadMetadata?) throws {
        if let metadata {
            guard Self.isRelativePath(metadata.relativePath) else {
                throw LibraryStoreError.invalidDownloadPath
            }
            guard metadata.byteCount >= 0 else {
                throw LibraryStoreError.invalidByteCount
            }
        }

        let episodeKey = Self.episodeIDString(episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        )).first else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        record.downloadRelativePath = metadata?.relativePath
        record.downloadByteCount = metadata?.byteCount
        var downloads = snapshot.downloads
        downloads[episodeID] = metadata
        try saveAndPublish(updatedSnapshot: snapshotReplacingEpisode(record, downloads: downloads))
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) throws {
        let episodeKey = Self.episodeIDString(episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        )).first else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        let wasUnplayed = record.progress == 0
        if isPlayed {
            guard let duration = record.duration, ProgressRules.hasKnownDuration(duration) else {
                throw LibraryStoreError.durationUnavailable
            }
            guard record.progress != duration else {
                return
            }
            record.progress = duration
        } else {
            guard record.progress != 0 else {
                return
            }
            record.progress = 0
        }
        let syncNeeded = try upsertSyncMarker(domain: .playback, entityID: record.stableID)
        try saveAndPublish(
            updatedSnapshot: snapshotReplacingEpisode(record),
            publishLibraryList: wasUnplayed != (record.progress == 0)
        )
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .playback, urgency: .immediate))
        }
    }

    @discardableResult
    private func upsert(_ episodes: [Episode], feedID: String) throws -> [StoredEpisodeRecord] {
        var records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.feedID == feedID }
        ))
        let existing = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let chapterEncoder = JSONEncoder()

        for (sourceOrder, episode) in episodes.enumerated() {
            let episodeID = EpisodeID(feedID: FeedID(rawValue: feedID), guid: episode.guid)
            let stableID = Self.episodeIDString(episodeID)
            let record = existing[stableID] ?? StoredEpisodeRecord()
            if existing[stableID] == nil {
                context.insert(record)
                records.append(record)
            }

            record.stableID = stableID
            record.feedID = feedID
            record.guid = episode.guid
            record.title = episode.title
            record.author = episode.author
            record.episodeDescription = episode.description
            record.enclosureURL = episode.enclosureURL.absoluteString
            record.publicationDate = episode.publicationDate
            if ProgressRules.hasKnownDuration(episode.duration) || !ProgressRules.hasKnownDuration(record.duration) {
                record.duration = episode.duration
            }
            record.artworkURL = episode.artworkURL?.absoluteString
            record.sourceOrder = sourceOrder
            record.chaptersData = try chapterEncoder.encode(episode.chapters)
        }
        return records
    }

    private func podcastRecord(matching podcastURL: URL) throws -> StoredPodcastRecord? {
        let address = podcastURL.absoluteString
        return try context.fetch(FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.requestedURL == address || $0.effectiveURL == address }
        )).first
    }

    private func makePodcastStub(url: URL) throws -> StoredPodcastRecord {
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let title = url.host(percentEncoded: false) ?? url.absoluteString
        let record = StoredPodcastRecord(
            feedID: UUID().uuidString.lowercased(),
            requestedURL: url.absoluteString,
            effectiveURL: url.absoluteString,
            title: title,
            author: nil,
            podcastDescription: nil,
            artworkURL: nil,
            followedOrder: (podcasts.map(\.followedOrder).max() ?? -1) + 1
        )
        context.insert(record)
        return record
    }

    @discardableResult
    private func ensurePodcastCursor(
        generation: UUID,
        feedID: String
    ) -> StoredPodcastActionCursorRecord {
        let key = Self.podcastCursorKey(generation: generation, feedID: feedID)
        if let record = try? context.fetch(FetchDescriptor<StoredPodcastActionCursorRecord>())
            .first(where: { $0.cursorIdentifier == key }) {
            return record
        }
        let record = StoredPodcastActionCursorRecord(
            cursorKey: key,
            generation: generation,
            feedID: feedID,
            cursor: 0,
            lastPulledAt: nil
        )
        context.insert(record)
        return record
    }

    private func removeMarker(domain: GPodderSyncDomain, entityID: String) throws {
        let key = "\(domain.rawValue)\u{1F}\(entityID)"
        for marker in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
        where marker.markerIdentifier == key {
            context.delete(marker)
        }
    }

    private func hasMarker(domain: GPodderSyncDomain, entityID: String) -> Bool {
        let key = "\(domain.rawValue)\u{1F}\(entityID)"
        return (try? context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
            .contains { $0.markerIdentifier == key }) ?? false
    }

    private func updateFeedMetadata(
        _ record: StoredPodcastRecord,
        metadata: FeedResponseMetadata
    ) {
        record.etag = metadata.etag
        record.lastModified = metadata.lastModified
        record.cacheExpiration = metadata.cacheExpiration
        record.retryAfter = metadata.retryAfter
    }

    private static func syncAccountSnapshot(_ record: StoredSyncAccountRecord) -> SyncAccountSnapshot? {
        guard let serverURL = URL(string: record.serverURL),
              let generation = UUID(uuidString: record.generation)
        else { return nil }
        return SyncAccountSnapshot(
            generation: generation,
            serverURL: serverURL,
            username: record.username,
            deviceID: record.deviceID,
            subscriptionCursor: record.subscriptionCursor,
            actionCursor: record.actionCursor,
            subscriptionLastPulledAt: record.subscriptionLastPulledAt,
            actionLastPulledAt: record.actionLastPulledAt,
            lastFullActionPull: record.lastFullActionPull,
            lastSuccessfulSync: record.lastSuccessfulSync
        )
    }

    @discardableResult
    private func upsertSyncMarker(
        domain: GPodderSyncDomain,
        entityID: String,
        modifiedAt: Date = .now,
        advancing: Bool = true
    ) throws -> Bool {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first else {
            return false
        }
        let markerKey = "\(domain.rawValue)\u{1F}\(entityID)"
        let records = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
        if let record = records.first(where: { $0.markerIdentifier == markerKey }) {
            record.generation = account.generation
            record.domainRaw = domain.rawValue
            record.entityID = entityID
            record.modifiedAt = advancing
                ? max(modifiedAt, record.modifiedAt.addingTimeInterval(0.001))
                : max(modifiedAt, record.modifiedAt)
        } else {
            guard let generation = UUID(uuidString: account.generation) else { return false }
            context.insert(StoredSyncMarkerRecord(
                markerKey: markerKey,
                generation: generation,
                domainRaw: domain.rawValue,
                entityID: entityID,
                modifiedAt: modifiedAt
            ))
        }
        return true
    }

    private func removeMatchingMarkers(_ sent: [GPodderSyncMarkerSnapshot]) throws {
        guard !sent.isEmpty else { return }
        let sentByIdentifier = Dictionary(uniqueKeysWithValues: sent.map { ($0.markerKey, $0) })
        for marker in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>()) {
            guard let snapshot = sentByIdentifier[marker.markerIdentifier],
                  marker.generation == snapshot.generation.uuidString,
                  marker.modifiedAt == snapshot.modifiedAt
            else { continue }
            context.delete(marker)
        }
    }

    private func deleteAccountScopedSyncRows() throws {
        for marker in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>()) {
            context.delete(marker)
        }
        for cursor in try context.fetch(FetchDescriptor<StoredPodcastActionCursorRecord>()) {
            context.delete(cursor)
        }
    }

    private func rollbackChanges() {
        context.rollback()
    }

    private static func podcastCursorKey(generation: UUID, feedID: String) -> String {
        "\(generation.uuidString)\u{1F}\(feedID)"
    }

    private func episodeMutation(
        for record: StoredEpisodeRecord,
        action: String,
        at date: Date
    ) -> GPodderEpisodeAction? {
        guard let podcast = try? context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == record.feedID
        }) else {
            return nil
        }
        let total = record.duration.map(Self.wholeSeconds)
        let position = Self.wholeSeconds(record.progress)
        let serverPosition: Int
        if let total, total > 0,
           ProgressRules.isComplete(position: record.progress, duration: record.duration) {
            serverPosition = total
        } else {
            serverPosition = position
        }
        return GPodderEpisodeAction(
            podcast: podcast.requestedURL,
            episode: record.enclosureURL,
            guid: record.guid,
            action: action,
            timestamp: Int(date.timeIntervalSince1970),
            position: serverPosition,
            started: total.map { _ in 0 },
            total: total,
            device: nil
        )
    }

    private static func wholeSeconds(_ value: TimeInterval) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= TimeInterval(Int.max) ? Int.max : Int(value)
    }

    private func snapshotReplacingEpisode(
        _ record: StoredEpisodeRecord,
        downloads: [EpisodeID: DownloadMetadata]? = nil
    ) -> LibrarySnapshot? {
        var episodes = snapshot.episodes
        guard let index = episodes.firstIndex(where: { $0.id == Self.episodeID(record) }) else {
            return nil
        }
        episodes[index] = Self.storedEpisodes(from: [record])[0]
        return LibrarySnapshot(
            podcasts: snapshot.podcasts,
            episodes: episodes,
            current: snapshot.current,
            position: snapshot.position,
            queue: snapshot.queue,
            downloads: downloads ?? snapshot.downloads,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }
    private func saveAndPublish(
        publishSnapshot: Bool = true,
        updatedSnapshot: LibrarySnapshot? = nil,
        publishLibraryList: Bool = false
    ) throws {
        let preparedSnapshot: LibrarySnapshot?
        let preparedList: LibraryListProjection?
        do {
            preparedSnapshot = publishSnapshot ? try updatedSnapshot ?? Self.makeSnapshot(context) : nil
            preparedList = publishLibraryList ? preparedSnapshot.map(Self.makeLibraryList) : nil
            try saveHook?()
            try context.save()
        } catch {
            context.rollback()
            throw LibraryStoreError.saveFailed
        }
        if let preparedSnapshot {
            snapshot = preparedSnapshot
            publishedSnapshot = preparedSnapshot
        }
        if let preparedList, preparedList != libraryList {
            libraryList = preparedList
            publishedLibraryList = preparedList
        }
    }

    private static func episodeIDString(_ episodeID: EpisodeID) -> String {
        "\(episodeID.feedID.rawValue.count):\(episodeID.feedID.rawValue)\(episodeID.guid)"
    }

    private static func episodeID(_ record: StoredEpisodeRecord) -> EpisodeID {
        EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid)
    }

    private static func isRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    private static func storedPodcast(_ record: StoredPodcastRecord) -> StoredPodcast {
        StoredPodcast(
            feedID: FeedID(rawValue: record.feedID),
            requestedURL: URL(string: record.requestedURL)!,
            effectiveURL: URL(string: record.effectiveURL)!,
            title: record.title,
            author: record.author,
            description: record.podcastDescription,
            artworkURL: record.artworkURL.flatMap(URL.init(string:)),
            websiteURL: record.websiteURL.flatMap(URL.init(string:)),
            categories: record.categoriesData.flatMap {
                try? JSONDecoder().decode([PodcastCategory].self, from: $0)
            } ?? [],
            copyright: record.copyright
        )
    }

    private static func makeLibraryList(_ snapshot: LibrarySnapshot) -> LibraryListProjection {
        let followedFeeds = Set(snapshot.podcasts.map(\.feedID))
        let episodes = RecentEpisodeRules.newestFirst(snapshot.episodes)
        var latest: [FeedID: (date: Date, id: EpisodeID)] = [:]
        var recentUnplayedCountByFeed: [FeedID: Int] = [:]
        var reachedPlayedEpisode: Set<FeedID> = []
        for (_, episode) in episodes where followedFeeds.contains(episode.id.feedID) {
            let feedID = episode.id.feedID
            if latest[feedID] == nil {
                latest[feedID] = (episode.publicationDate ?? .distantPast, episode.id)
            }
            guard !reachedPlayedEpisode.contains(feedID) else { continue }
            if RecentEpisodeRules.isListened(episode) {
                reachedPlayedEpisode.insert(feedID)
            } else {
                recentUnplayedCountByFeed[feedID, default: 0] += 1
            }
        }
        for feedID in recentUnplayedCountByFeed.keys where !reachedPlayedEpisode.contains(feedID) {
            recentUnplayedCountByFeed.removeValue(forKey: feedID)
        }
        let podcasts = snapshot.podcasts.enumerated().sorted { lhs, rhs in
            let leftDate = latest[lhs.element.feedID]?.date ?? .distantPast
            let rightDate = latest[rhs.element.feedID]?.date ?? .distantPast
            return leftDate == rightDate ? lhs.offset < rhs.offset : leftDate > rightDate
        }.map(\.element)
        return LibraryListProjection(
            podcasts: podcasts,
            latestEpisodeByFeed: latest.mapValues { $0.id },
            recentUnplayedCountByFeed: recentUnplayedCountByFeed
        )
    }

    private static func makeSnapshot(_ context: ModelContext) throws -> LibrarySnapshot {
        let podcastRecords = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).filter(\.isSubscribed)
        let episodeRecords = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let playback = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first
        let podcasts = podcastRecords
            .sorted { ($0.followedOrder, $0.feedID) < ($1.followedOrder, $1.feedID) }
            .map(storedPodcast)

        let episodes = storedEpisodes(from: episodeRecords)
        let episodeIDs = Dictionary(uniqueKeysWithValues: episodeRecords.map {
            ($0.stableID, EpisodeID(feedID: FeedID(rawValue: $0.feedID), guid: $0.guid))
        })
        let queue = episodeRecords
            .compactMap { record in record.queuePosition.map { ($0, record.stableID) } }
            .sorted { $0.0 < $1.0 }
            .compactMap { episodeIDs[$0.1] }
        let downloads = downloadMetadata(from: episodes)

        return LibrarySnapshot(
            podcasts: podcasts,
            episodes: episodes,
            current: playback?.currentEpisodeKey.flatMap { episodeIDs[$0] },
            position: playback?.position ?? 0,
            queue: queue,
            downloads: downloads,
            rate: playback.map { $0.rate.isFinite && $0.rate > 0 ? $0.rate : 1 } ?? 1,
            sleepDeadline: playback?.sleepDeadline,
            sleepEndEpisode: playback?.sleepEndEpisodeKey.flatMap { episodeIDs[$0] }
        )
    }

    private static func downloadMetadata(
        from episodes: [StoredEpisode]
    ) -> [EpisodeID: DownloadMetadata] {
        Dictionary(uniqueKeysWithValues: episodes.compactMap { episode in
            episode.download.map { (episode.id, $0) }
        })
    }

    private static func storedEpisodes(from records: [StoredEpisodeRecord]) -> [StoredEpisode] {
        return records
            .sorted { ($0.feedID, $0.sourceOrder, $0.guid) < ($1.feedID, $1.sourceOrder, $1.guid) }
            .map { record in
                let episodeID = EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid)
                let download = record.downloadRelativePath.flatMap { path in
                    record.downloadByteCount.map { DownloadMetadata(relativePath: path, byteCount: $0) }
                }
                return StoredEpisode(
                    id: episodeID,
                    title: record.title,
                    author: record.author,
                    description: record.episodeDescription,
                    enclosureURL: URL(string: record.enclosureURL)!,
                    publicationDate: record.publicationDate,
                    duration: record.duration,
                    artworkURL: record.artworkURL.flatMap(URL.init(string:)),
                    progress: record.progress,
                    lastListenedAt: record.lastListenedAt,
                    download: download,
                    chaptersData: record.chaptersData
                )
            }
    }
}
// swiftlint:enable file_length
