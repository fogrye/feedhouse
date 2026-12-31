import CryptoKit
import Foundation
import FeedHouseCore
import SwiftData

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
actor LibraryDatabase {
    private typealias StoredPodcastRecord = SchemaV15.StoredPodcastRecord
    private typealias StoredEpisodeRecord = SchemaV14.StoredEpisodeRecord
    private typealias StoredPlaybackRecord = SchemaV7.StoredPlaybackRecord
    private typealias StoredSyncMarkerRecord = SchemaV6.StoredSyncMarkerRecord
    private typealias StoredSyncAccountRecord = SchemaV6.StoredSyncAccountRecord
    private var saveHook: (@Sendable () throws -> Void)?
    private var container: ModelContainer?
    private var openedContext: ModelContext?
    private var context: ModelContext { openedContext! }
    private var snapshot: LibrarySnapshot = .empty
    private var libraryList = LibraryListProjection(
        podcasts: [], latestEpisodeByFeed: [:], recentUnplayedCountByFeed: [:]
    )
    private var publishedChanges: LibrarySnapshotChanges?
    private var publishedLibraryList: LibraryListProjection?
    private var syncRequests: [LibrarySyncRequest] = []
    private var listeningChanges: [EpisodeListeningChange] = []
    /// Podcasts merged into another this transaction, keyed by the GUID that went → the one that stayed.
    private var podcastGUIDMerges: [String: String] = [:]
    // Each submitted operation owns one commit; repository methods only request publication.
    private var pendingSave = false
    private var pendingSnapshot = false
    private var pendingLibraryList = false
    /// Where each episode sits in `snapshot.episodes` and its feed order, so a transaction that only edits
    /// existing episodes patches the snapshot instead of rebuilding it from every record.
    private var episodeIndex = EpisodeIndex(keys: [], sourceOrder: [:])
    private var pendingEpisodeIndex: EpisodeIndex?
    private var pendingEditedPositions: [Int]?
    #if DEBUG
    /// What operations cost, for tests that check work doesn't grow with the library (`LibraryWorkTests`).
    private(set) var work = LibraryWork()
    func resetWork() { work = LibraryWork() }
    #endif

    /// Every fetch goes through here (enforced by the `library_fetch` lint rule), so tests can count them.
    private func fetch<Model: PersistentModel>(
        _ descriptor: FetchDescriptor<Model>, in context: ModelContext
    ) throws -> [Model] {
        // swiftlint:disable:next library_fetch
        let results = try context.fetch(descriptor)
        #if DEBUG
        work.fetchCalls += 1
        work.rowsFetched += results.count
        if Model.self == StoredEpisodeRecord.self { work.episodeRowsFetched += results.count }
        #endif
        return results
    }
    /// Records saved by writes that didn't publish; the next publishing write rebuilds them, since its own
    /// transaction no longer lists them as changed.
    private var unpublishedFeeds: Set<String> = []
    private var unpublishedPodcasts = false
    /// Podcasts followed at or after this date carry their follow date; nil means follow dates aren't used.
    private var followDatesSince: Date?

    nonisolated static func defaultStoreURL() throws -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Library.store")
    }

    /// A reader on this store for display-only queries, which mustn't wait behind transactions.
    func makeReader() -> LibraryReader {
        LibraryReader(container: container!)
    }

    func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil,
        followDatesSince: Date? = nil
    ) throws -> LibraryDatabaseResult<LibrarySnapshot> {
        precondition(openedContext == nil, "LibraryDatabase can only be opened once")
        let schema = Schema(versionedSchema: SchemaV15.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(
                "Library",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        } else {
            let storeURL = try storeURL ?? Self.defaultStoreURL()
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
            migrationPlan: FeedHouseMigrationPlan.self,
            configurations: [configuration]
        )
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var openedEpisodes: [StoredEpisodeRecord] = []
        do {
            // swiftlint:disable:next episode_table_scan - migrations and the snapshot, only at open
            let episodes = try fetch(FetchDescriptor<StoredEpisodeRecord>(), in: context)
            openedEpisodes = episodes
            let markers = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
            let markerTimes = Dictionary(
                markers.filter { $0.domainRaw == GPodderSyncDomain.playback.rawValue }
                    .map { ($0.entityID, $0.modifiedAt) },
                uniquingKeysWith: max
            )
            var changed = false
            for episode in episodes where episode.listenPassID == nil {
                episode.listenPassID = UUID().uuidString
                episode.furthestProgress = max(0, episode.progress)
                episode.playedState = ProgressRules.isComplete(
                    position: episode.progress, duration: episode.duration
                )
                episode.listeningUpdatedAt = episode.lastListenedAt ?? markerTimes[episode.stableID]
                if episode.playedState == true {
                    episode.completedAt = episode.listeningUpdatedAt
                }
                changed = true
            }
            let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            let accounts = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context)
            for account in accounts where account.serverKindRaw == nil && !account.needsFullRepair {
                account.needsFullRepair = true
                changed = true
            }
            // A previewed podcast (revision -1) was never followed here, so it isn't an unfollow.
            for podcast in podcasts where !podcast.isSubscribed && podcast.localSubscriptionRevision == 0 {
                podcast.localSubscriptionRevision = 1
                podcast.localSubscriptionChangedAt = markers.first {
                    $0.entityID == podcast.feedID
                        && $0.domainRaw == GPodderSyncDomain.subscriptions.rawValue
                }?.modifiedAt
                changed = true
            }
            let episodeByKey = Dictionary(uniqueKeysWithValues: episodes.map { ($0.stableID, $0) })
            let podcastByKey = Dictionary(uniqueKeysWithValues: podcasts.map { ($0.feedID, $0) })
            let deviceByGeneration = Dictionary(uniqueKeysWithValues: accounts.map { ($0.generation, $0.deviceID) })
            // Every write adds its URLs' aliases, so only a store from before aliases existed needs this backfill.
            var anyAlias = FetchDescriptor<SchemaV6.StoredURLAliasRecord>()
            anyAlias.fetchLimit = 1
            let needsAliases = try fetch(anyAlias, in: context).isEmpty
            var aliasIdentifiers = Set<String>()
            func insertAlias(kind: String, url: String, feedID: String?, target: String) {
                guard let normalized = FeedURLNormalizer.normalize(url)?.absoluteString else { return }
                let identifier = [kind, feedID ?? "", normalized].joined(separator: "|")
                guard aliasIdentifiers.insert(identifier).inserted else { return }
                let alias = SchemaV6.StoredURLAliasRecord()
                alias.stableID = identifier
                alias.kindRaw = kind
                alias.normalizedURL = normalized
                alias.feedID = feedID
                alias.targetID = target
                context.insert(alias)
                changed = true
            }
            for podcast in podcasts where needsAliases {
                insertAlias(kind: "feed", url: podcast.requestedURL, feedID: nil, target: podcast.feedID)
                insertAlias(kind: "feed", url: podcast.effectiveURL, feedID: nil, target: podcast.feedID)
            }
            for episode in episodes where needsAliases {
                insertAlias(
                    kind: "episode", url: episode.enclosureURL,
                    feedID: episode.feedID, target: episode.stableID
                )
            }
            for marker in markers where marker.payloadData == nil {
                let event: SyncOutboxEvent
                if marker.domainRaw == GPodderSyncDomain.subscriptions.rawValue,
                   let podcast = podcastByKey[marker.entityID] {
                    event = SyncOutboxEvent(
                        version: 1, subscribedURL: podcast.requestedURL,
                        isSubscribed: podcast.isSubscribed, action: nil
                    )
                } else if marker.domainRaw == GPodderSyncDomain.playback.rawValue,
                          let episode = episodeByKey[marker.entityID],
                          let podcast = podcastByKey[episode.feedID] {
                    let total = episode.duration.flatMap { $0.isFinite && $0 > 0 ? Int($0) : nil }
                    let position = episode.progress.isFinite && episode.progress >= 0
                        ? Int(min(episode.progress, Double(Int.max))) : 0
                    event = SyncOutboxEvent(
                        version: 1, subscribedURL: nil, isSubscribed: nil,
                        action: GPodderEpisodeAction(
                            podcast: podcast.requestedURL, episode: episode.enclosureURL,
                            guid: episode.guid, action: "play",
                            timestamp: Int(marker.modifiedAt.timeIntervalSince1970),
                            position: total.map { episode.playedState == true ? $0 : position } ?? position,
                            started: total.map { _ in 0 }, total: total,
                            device: deviceByGeneration[marker.generation]
                        )
                    )
                } else {
                    throw LibraryStoreError.saveFailed
                }
                guard let generation = UUID(uuidString: marker.generation) else {
                    throw LibraryStoreError.saveFailed
                }
                let replacement = StoredSyncMarkerRecord(
                    markerKey: UUID().uuidString, generation: generation,
                    domainRaw: marker.domainRaw, entityID: marker.entityID,
                    modifiedAt: marker.modifiedAt
                )
                replacement.payloadData = try JSONEncoder().encode(event)
                replacement.kindRaw = event.action == nil ? "subscription" : "checkpoint"
                replacement.passID = episodeByKey[marker.entityID]?.listenPassID
                replacement.localRevision = 1
                context.insert(replacement)
                context.delete(marker)
                changed = true
            }
            if changed { try saveHook?(); try context.save() }
        } catch {
            context.rollback()
            throw error
        }
        self.followDatesSince = followDatesSince
        let (initialSnapshot, initialIndex) = try makeSnapshot(context, episodeRecords: openedEpisodes)
        let initialList = LibraryListProjection.make(initialSnapshot)
        self.container = container
        openedContext = context
        self.saveHook = saveHook
        snapshot = initialSnapshot
        episodeIndex = initialIndex
        libraryList = initialList
        return LibraryDatabaseResult(
            value: initialSnapshot,
            changes: nil,
            libraryList: initialList,
            syncRequests: [],
            listeningChanges: [],
            podcastGUIDChanges: [:]
        )
    }

    // ponytail: whole transactions serialize here; split only with an explicit atomicity policy.
    func perform<Value: Sendable>(
        _ operation: @Sendable (isolated LibraryDatabase) throws -> Value
    ) throws -> LibraryDatabaseResult<Value> {
        precondition(openedContext != nil, "Open the library before submitting work")
        publishedChanges = nil
        publishedLibraryList = nil
        syncRequests.removeAll(keepingCapacity: true)
        listeningChanges.removeAll(keepingCapacity: true)
        podcastGUIDMerges.removeAll()
        do {
            let value = try operation(self)
            if pendingSave {
                pendingEpisodeIndex = nil
                pendingEditedPositions = nil
                let preparedSnapshot = try pendingSnapshot ? patchedSnapshot() : nil
                let preparedIndex = pendingEpisodeIndex
                let unpublished = pendingSnapshot ? nil : touchedRecords()
                let sessionChanged = preparedSnapshot.map {
                    $0.current != snapshot.current || $0.queue != snapshot.queue
                } ?? false
                let preparedList = pendingLibraryList || sessionChanged
                    ? preparedSnapshot.map(LibraryListProjection.make) : nil
                #if DEBUG
                work.savedModels += context.insertedModelsArray.count + context.changedModelsArray.count
                    + context.deletedModelsArray.count
                work.savedEpisodeRows += (Array(context.insertedModelsArray) + Array(context.changedModelsArray)
                    + Array(context.deletedModelsArray)).filter { $0 is StoredEpisodeRecord }.count
                #endif
                do {
                    try saveHook?()
                    try context.save()
                } catch {
                    throw LibraryStoreError.saveFailed
                }
                // Only slices that actually differ are published, and the comparison happens here, off the
                // main actor, so writes that leave what the library shows unchanged notify no one.
                if let preparedSnapshot {
                    let changes = LibrarySnapshotChanges(
                        from: snapshot, to: preparedSnapshot, editedPositions: pendingEditedPositions
                    )
                    snapshot = preparedSnapshot
                    if let preparedIndex { episodeIndex = preparedIndex }
                    (unpublishedFeeds, unpublishedPodcasts) = ([], false)
                    if !changes.isEmpty { publishedChanges = changes }
                }
                if let unpublished {
                    unpublishedFeeds.formUnion(unpublished.feeds)
                    unpublishedPodcasts = unpublishedPodcasts || unpublished.podcasts
                }
                if let preparedList, preparedList != libraryList {
                    libraryList = preparedList
                    publishedLibraryList = preparedList
                }
            }
            let result = LibraryDatabaseResult(
                value: value,
                changes: publishedChanges,
                libraryList: publishedLibraryList,
                syncRequests: syncRequests,
                listeningChanges: listeningChanges,
                podcastGUIDChanges: podcastGUIDMerges
            )
            publishedChanges = nil
            pendingSave = false
            pendingSnapshot = false
            pendingLibraryList = false
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            listeningChanges.removeAll(keepingCapacity: true)
            podcastGUIDMerges.removeAll()
            return result
        } catch {
            context.rollback()
            publishedChanges = nil
            pendingSave = false
            pendingSnapshot = false
            pendingLibraryList = false
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            listeningChanges.removeAll(keepingCapacity: true)
            podcastGUIDMerges.removeAll()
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
        try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first.flatMap(Self.syncAccountSnapshot)
    }

    func removeSyncAccount() throws {
        for account in try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context) {
            context.delete(account)
        }
        try deleteAccountScopedSyncRows()
        try saveAndPublish(publishSnapshot: false)
    }


    private func requireGeneration(_ expectedGeneration: UUID) throws {
        guard let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard account.generation == expectedGeneration.uuidString else {
            throw CancellationError()
        }
    }


    func unfollow(feedID: FeedID) throws {
        guard let record = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context).first(where: {
            $0.feedID == feedID.rawValue
        }) else {
            return
        }

        record.isSubscribed = false
        try suppressNotifications(feedID: record.feedID)
        let syncNeeded = try upsertSyncMarker(domain: .subscriptions, entityID: record.feedID)
        try saveAndPublish(publishLibraryList: true)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .subscriptions))
        }
    }

    func commitRemoteSubscriptions(
        additions: [URL], removals: [URL], cursor: Int?,
        pulledAt: Date, isFullPull: Bool = false, expectedGeneration: UUID
    ) throws -> [FeedID] {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        let additions = Set(additions.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let removals = Set(removals.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let records = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        var subscribed = [FeedID]()
        var droppedFormerAddress = false
        for address in additions {
            guard let url = URL(string: address) else { continue }
            let record = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
            try adoptProxiedAddress(record, from: url)
            try reconcileSubscription(record, incoming: true, generation: expectedGeneration)
            if record.isSubscribed { subscribed.append(FeedID(rawValue: record.feedID)) }
        }
        for address in removals {
            guard let url = URL(string: address), let record = try podcastRecord(matching: url) else { continue }
            // The podcast may still be listed under the address it has now.
            guard Self.isCurrentAddress(url, of: record) else {
                droppedFormerAddress = true
                continue
            }
            try reconcileSubscription(record, incoming: false, generation: expectedGeneration)
        }
        if isFullPull {
            let covered = additions.union(additions.compactMap { URL(string: $0).flatMap(Self.originalAddress(of:)) })
            for record in records where !covered.contains(record.requestedURL)
                && !covered.contains(record.effectiveURL) {
                try reconcileSubscription(record, incoming: false, generation: expectedGeneration)
            }
        }
        try mergeDuplicatePodcasts()
        // Only the full list tells. Pulls overlap, so an event seen again under the same cursor doesn't ask twice.
        if droppedFormerAddress, !isFullPull, cursor.map({ $0 > account.subscriptionCursor }) ?? true {
            account.needsFullRepair = true
        }
        if let cursor {
            if isFullPull {
                account.subscriptionCursor = cursor
            } else if cursor < account.subscriptionCursor {
                account.needsFullRepair = true
            } else {
                account.subscriptionCursor = cursor
            }
        } else {
            account.needsFullRepair = true
        }
        account.subscriptionLastPulledAt = pulledAt
        try saveAndPublish(publishLibraryList: true)
        return subscribed
    }

    /// Whether `url` names the podcast by the address it has now, not by one kept from a merge.
    private static func isCurrentAddress(_ url: URL, of record: StoredPodcastRecord) -> Bool {
        let original = originalAddress(of: url) ?? url.absoluteString
        if let current = URL(string: record.effectiveURL).flatMap(originalAddress(of:)) { return current == original }
        return addresses(of: record).contains(original)
    }

    private func reconcileSubscription(
        _ record: StoredPodcastRecord, incoming: Bool, generation: UUID
    ) throws {
        let row = try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context)
            .first { $0.generation == generation.uuidString && $0.feedID == record.feedID }
        let previous = row?.serverSubscribed
        let pending = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
            .filter { $0.generation == generation.uuidString
                && $0.domainRaw == GPodderSyncDomain.subscriptions.rawValue
                && $0.entityID == record.feedID }
        if pending.isEmpty {
            // A podcast only previewed here (revision -1) takes the server's word, as one never stored would.
            if previous != incoming
                && !(previous == nil && !record.isSubscribed && record.localSubscriptionRevision >= 0) {
                record.isSubscribed = incoming
                if incoming {
                    record.notificationBaselineReady = false
                    // A follow that arrives by sync isn't a follow made here: the date still held is the
                    // listener's earlier local change (an unfollow). Merge decisions use the sync markers'
                    // own dates, and `localSubscriptionRevision` stays as it is.
                    record.localSubscriptionChangedAt = nil
                } else {
                    try suppressNotifications(feedID: record.feedID)
                }
            }
        } else if record.isSubscribed == incoming {
            for event in pending where event.batchID == nil { context.delete(event) }
        }
        try setServerSubscription(record.feedID, membership: incoming, generation: generation)
    }


    func commitRemoteEpisodeActions(
        _ actions: [GPodderEpisodeAction], cursor: Int?,
        responseServerTime: Date? = nil, pulledAt: Date, isFullPull: Bool,
        activeEpisodeID: EpisodeID?, expectedGeneration: UUID
    ) throws {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        _ = try applyRemoteActions(actions, generation: expectedGeneration,
                                   serverTime: responseServerTime, activeEpisodeID: activeEpisodeID)
        if let cursor {
            if isFullPull {
                account.actionCursor = cursor
            } else if cursor < account.actionCursor {
                account.needsFullRepair = true
            } else {
                account.actionCursor = cursor
            }
        } else {
            account.needsFullRepair = true
        }
        account.actionLastPulledAt = pulledAt
        try saveAndPublish(publishLibraryList: true)
    }


    /// The newest play action the server holds for a started, unfinished episode, if it is newer than `date` and than
    /// every play action this device made. Actions carry no device (servers drop it), so time tells them apart: this
    /// device's own come back with the very second they were made at.
    func newestRemotePlay(after date: Date) throws -> RemotePlay? {
        guard let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first else { return nil }
        var ownNewest = FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.lastLocalWireTimestamp > 0 },
            sortBy: [SortDescriptor(\.lastLocalWireTimestamp, order: .reverse)]
        )
        ownNewest.fetchLimit = 1
        let own = try fetch(ownNewest, in: context).first?.lastLocalWireTimestamp ?? 0
        let threshold = max(date, Date(timeIntervalSince1970: TimeInterval(own)))
        let generation = account.generation
        let never = Date.distantPast
        // Ties are broken the same way every time. Finished episodes are passed over, a page at a time, however many
        // there are: they must not hide an older one that is still going.
        var newest = FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>(
            predicate: #Predicate { $0.generation == generation && ($0.eventTime ?? never) > threshold },
            sortBy: [SortDescriptor(\.eventTime, order: .reverse), SortDescriptor(\.fingerprint)]
        )
        let page = 100
        newest.fetchLimit = page
        var offset = 0
        while true {
            newest.fetchOffset = offset
            let heads = try fetch(newest, in: context)
            guard !heads.isEmpty else { return nil }
            let keys = heads.map(\.episodeID)
            let started = try fetch(FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { keys.contains($0.stableID) && $0.playedState != true && $0.progress > 0 }
            ), in: context)
            let episodes = Dictionary(started.map { ($0.stableID, $0) }, uniquingKeysWith: { first, _ in first })
            for head in heads {
                guard let eventTime = head.eventTime, let episode = episodes[head.episodeID],
                      try JSONDecoder().decode(GPodderEpisodeAction.self, from: head.encodedAction).action == "play"
                else { continue }
                return RemotePlay(episodeID: Self.episodeID(episode), date: eventTime)
            }
            guard heads.count == page else { return nil }
            offset += page
        }
    }

    func commitSyncBaseline(
        configuration: GPodderConfiguration, generation: UUID, credentialKey: String,
        serverKindRaw: String, actionCursorSupported: Bool?,
        subscriptions: GPodderSubscriptionPullResult,
        actions: GPodderEpisodeActionPullResult,
        activeEpisodeID: EpisodeID?, at date: Date
    ) throws -> SyncAccountSnapshot {
        let serverURLs = Set(subscriptions.add.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        for old in try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context) { context.delete(old) }
        try deleteAccountScopedSyncRows()
        let account = StoredSyncAccountRecord(
            generation: generation, serverURL: configuration.serverURL.absoluteString,
            username: configuration.username, deviceID: configuration.deviceID,
            subscriptionCursor: subscriptions.timestamp, actionCursor: actions.serverTimestamp ?? 0,
            subscriptionLastPulledAt: date, actionLastPulledAt: date,
            lastFullActionPull: date
        )
        account.credentialKey = credentialKey
        account.serverKindRaw = serverKindRaw
        account.actionCursorSupported = actionCursorSupported
        account.baselineComplete = true
        account.needsFullRepair = actions.serverTimestamp == nil
        context.insert(account)
        try resetForeignProxyAddresses(podcasts, listed: serverURLs)
        var proxiedByOriginal: [String: URL] = [:]
        for raw in serverURLs {
            if let url = URL(string: raw), let original = Self.originalAddress(of: url) { proxiedByOriginal[original] = url }
        }
        for podcast in podcasts {
            var onServer = serverURLs.contains(podcast.requestedURL)
                || serverURLs.contains(podcast.effectiveURL)
            // The server lists a proxied address for a podcast held under its original one: the same podcast.
            if let proxied = Self.addresses(of: podcast).lazy.compactMap({ proxiedByOriginal[$0] }).first,
               !serverURLs.contains(podcast.effectiveURL),
               // A stub already holding that address is merged into this podcast below instead.
               !podcasts.contains(where: { $0 !== podcast && ($0.requestedURL == proxied.absoluteString
                   || $0.effectiveURL == proxied.absoluteString) }) {
                try adoptProxiedAddress(podcast, from: proxied)
                onServer = true
            }
            if !podcast.isSubscribed && podcast.localSubscriptionRevision <= 0 && onServer {
                podcast.isSubscribed = true
                podcast.notificationBaselineReady = false
            }
            try setServerSubscription(podcast.feedID, membership: onServer, generation: generation)
            if podcast.isSubscribed != onServer {
                _ = try upsertSyncMarker(domain: .subscriptions, entityID: podcast.feedID,
                                         modifiedAt: podcast.localSubscriptionChangedAt ?? date)
            }
        }
        for raw in serverURLs {
            guard let url = URL(string: raw) else { continue }
            let record = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
            if !podcasts.contains(where: { $0.feedID == record.feedID }) {
                record.isSubscribed = true
                try setServerSubscription(record.feedID, membership: true, generation: generation)
            }
        }
        try mergeDuplicatePodcasts()
        // Only listening that existed here before the merge is local work to upload; state the server
        // just supplied must not be echoed back under this device, nor history the server already holds.
        let locallyListened = try fetch(FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate {
            $0.furthestProgress > 0 || $0.playedState == true || $0.lastLocalExplicitAt != nil
        }), in: context).map(\.stableID)
        let serverHolds = try episodesMatchingServer(actions.actions)
        _ = try applyRemoteActions(
            actions.actions, generation: generation, serverTime: actions.responseServerTime,
            activeEpisodeID: activeEpisodeID
        )
        for episode in try fetch(
            FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { locallyListened.contains($0.stableID) }),
            in: context
        ) where !serverHolds.contains(episode.stableID) {
            let kind: String
            if episode.lastLocalExplicitAt != nil && episode.playedState != true
                && episode.furthestProgress == 0 {
                kind = "reset"
            } else {
                kind = episode.playedState == true ? "completion" : "checkpoint"
            }
            try enqueueListeningIntent(
                episode, kind: kind, at: episode.listeningUpdatedAt ?? date
            )
        }
        try saveAndPublish(publishLibraryList: true)
        return Self.syncAccountSnapshot(account)!
    }

    /// Puts podcasts back on their own addresses where they still hold a proxied one the connected server doesn't
    /// list: it is another account's, and its token must not be sent to this server.
    private func resetForeignProxyAddresses(_ podcasts: [StoredPodcastRecord], listed: Set<String>) throws {
        func own(_ address: String) -> URL? {
            guard !listed.contains(address), let url = URL(string: address) else { return nil }
            return ProxiedFeedURL.original(of: url).flatMap(FeedURLNormalizer.normalize)
        }
        for podcast in podcasts {
            if let effective = own(podcast.effectiveURL) {
                try repointFeed(podcast, to: effective)
                Self.assign(\.etag, nil, to: podcast)
                Self.assign(\.lastModified, nil, to: podcast)
                Self.assign(\.nextFeedAttemptAt, nil, to: podcast)
            }
            if let requested = own(podcast.requestedURL) {
                Self.assign(\.requestedURL, requested.absoluteString, to: podcast)
            }
        }
    }

    /// The addresses an episode is reported under, for the connected server only: nil when they are another
    /// account's or exist only on another proxy.
    private static func outgoingAddresses(
        _ podcast: StoredPodcastRecord, _ episode: StoredEpisodeRecord
    ) -> (podcast: String, episode: String)? {
        guard hasServerAddress(podcast),
              let feed = URL(string: podcast.effectiveURL), let enclosure = URL(string: episode.enclosureURL),
              let audio = ProxiedFeedURL.rebased(enclosure, onto: feed) else { return nil }
        return (podcast.effectiveURL, audio.absoluteString)
    }

    /// Local episodes whose listening state the server's newest action for them already states: nothing to upload.
    private func episodesMatchingServer(_ actions: [GPodderEpisodeAction]) throws -> Set<String> {
        guard !actions.isEmpty else { return [] }
        let lookup = try remoteEpisodeActionLookup()
        var newest: [String: GPodderEpisodeAction] = [:]
        for action in actions where action.action == "play" || action.action == "new" {
            let podcast = FeedURLNormalizer.normalize(action.podcast).flatMap { lookup.podcast(matching: $0.absoluteString) }
            guard let episode = podcast.flatMap({ remoteEpisodeRecord(for: action, podcast: $0, lookup: lookup) })
                ?? lookup.episodeAnywhere(for: action) else { continue }
            if let prior = newest[episode.stableID], (prior.timestamp ?? 0) > (action.timestamp ?? 0) { continue }
            newest[episode.stableID] = action
        }
        var matching = Set<String>()
        for (id, action) in newest where action.action == "play" {
            guard let episode = lookup.recordsByID[id] else { continue }
            let position = action.position ?? 0
            if episode.playedState == true {
                if let total = action.total, total > 0, position >= total { matching.insert(id) }
            } else if position == Self.wholeSeconds(episode.furthestProgress) {
                matching.insert(id)
            }
        }
        return matching
    }

    func importLegacySyncState(_ legacy: GPodderLegacyImportSnapshot) throws {
        do {
            let existing = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first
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
                account.needsFullRepair = true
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
            // Nothing below inserts or re-keys episodes, so one index serves every action.
            let lookup = legacy.episodeActions.isEmpty ? nil : try remoteEpisodeActionLookup()
            for action in legacy.episodeActions {
                guard let lookup,
                      let podcastURL = FeedURLNormalizer.normalize(action.podcast),
                      let podcast = try podcastRecord(matching: podcastURL)
                else { continue }
                guard let episode = remoteEpisodeRecord(for: action, podcast: podcast, lookup: lookup) else {
                    continue
                }
                try upsertSyncMarker(
                    domain: .playback,
                    entityID: episode.stableID,
                    modifiedAt: action.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                        ?? .distantPast,
                    advancing: false
                )
            }
            try saveAndPublish(publishSnapshot: false)
        } catch {
            rollbackChanges()
            throw error
        }
    }


    private struct RemoteEpisodeActionLookup {
        let podcastsByURL: [String: StoredPodcastRecord]
        /// Feed aliases' targets by normalized URL, for actions naming a podcast by an address it moved from.
        let feedIDsByAlias: [String: String]
        let podcastsByFeedID: [String: StoredPodcastRecord]
        let recordsByID: [String: StoredEpisodeRecord]
        let recordsByFeedAndEnclosure: [String: [String: StoredEpisodeRecord]]
        let recordsByEnclosure: [String: StoredEpisodeRecord]
        let recordsByGUID: [String: [StoredEpisodeRecord]]

        /// The podcast `podcastRecord(matching:)` finds, without fetching the podcast and alias tables per action.
        func podcast(matching address: String) -> StoredPodcastRecord? {
            if let found = podcastsByURL[address] ?? feedIDsByAlias[address].flatMap({ podcastsByFeedID[$0] }) {
                return found
            }
            // A proxied address names the podcast its original address names.
            guard let url = URL(string: address), let original = LibraryDatabase.originalAddress(of: url) else {
                return nil
            }
            return podcastsByURL[original] ?? feedIDsByAlias[original].flatMap { podcastsByFeedID[$0] }
        }

        /// The episode an action names by its URL, or its guid when that is unique, in any podcast.
        func episodeAnywhere(for action: GPodderEpisodeAction) -> StoredEpisodeRecord? {
            if let url = FeedURLNormalizer.normalize(action.episode), let record = recordsByEnclosure[url.absoluteString] {
                return record
            }
            if let guid = action.guid, !guid.isEmpty, let candidates = recordsByGUID[guid], candidates.count == 1 {
                return candidates[0]
            }
            return nil
        }
    }

    /// Indexes every episode once per sync pull, or only `feedID`'s when the caller resolves actions for one podcast.
    private func remoteEpisodeActionLookup(feedID: String? = nil) throws -> RemoteEpisodeActionLookup {
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        let episodes: [StoredEpisodeRecord]
        if let feedID {
            episodes = try fetch(
                FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { $0.feedID == feedID }), in: context
            )
        } else {
            // swiftlint:disable:next episode_table_scan - indexes every episode once per sync pull
            episodes = try fetch(FetchDescriptor<StoredEpisodeRecord>(), in: context)
        }
        let recordsByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.stableID, $0) })
        var recordsByEnclosure: [String: StoredEpisodeRecord] = [:]
        var recordsByGUID: [String: [StoredEpisodeRecord]] = [:]
        for record in episodes {
            if recordsByEnclosure[record.enclosureURL] == nil { recordsByEnclosure[record.enclosureURL] = record }
            recordsByGUID[record.guid, default: []].append(record)
        }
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
        var feedIDsByAlias: [String: String] = [:]
        for alias in try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.kindRaw == "feed" }
        ), in: context) where feedIDsByAlias[alias.normalizedURL] == nil {
            feedIDsByAlias[alias.normalizedURL] = alias.targetID
        }

        return RemoteEpisodeActionLookup(
            podcastsByURL: podcastsByURL,
            feedIDsByAlias: feedIDsByAlias,
            podcastsByFeedID: Dictionary(podcasts.map { ($0.feedID, $0) }, uniquingKeysWith: { first, _ in first }),
            recordsByID: recordsByID,
            recordsByFeedAndEnclosure: recordsByFeedAndEnclosure,
            recordsByEnclosure: recordsByEnclosure,
            recordsByGUID: recordsByGUID
        )
    }

    /// Every address a gPodder action can name this podcast by: its own URLs and the feed aliases pointing at it.
    private func remotePodcastURLs(feedID: String) throws -> Set<String> {
        var podcast = FetchDescriptor<StoredPodcastRecord>(predicate: #Predicate { $0.feedID == feedID })
        podcast.fetchLimit = 1
        var urls = Set(try fetch(podcast, in: context).flatMap { [$0.requestedURL, $0.effectiveURL] })
        let aliases = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.targetID == feedID && $0.kindRaw == "feed" }
        ), in: context)
        urls.formUnion(aliases.map(\.normalizedURL))
        return urls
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

        guard let enclosureURL = FeedURLNormalizer.normalize(action.episode) else { return nil }
        if let direct = lookup.recordsByFeedAndEnclosure[podcast.feedID]?[enclosureURL.absoluteString] {
            return direct
        }
        let identifier = ["episode", podcast.feedID, enclosureURL.absoluteString].joined(separator: "|")
        var descriptor = FetchDescriptor<SchemaV6.StoredURLAliasRecord>(predicate: #Predicate { $0.stableID == identifier })
        descriptor.fetchLimit = 1
        let alias = try? fetch(descriptor, in: context).first
        return alias.flatMap { lookup.recordsByID[$0.targetID] }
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
        in podcasts: [StoredPodcastRecord],
        feedID: String?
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
            // A previewed podcast's first follow counts from zero, like a podcast never stored.
            if existing.localSubscriptionRevision < 0 { existing.localSubscriptionRevision = 0 }
            existing.podcastGUID = podcast.guid
            existing.notificationBaselineReady = false
            existing.nextFeedAttemptAt = nil
            return FollowRecordResult(
                record: existing,
                outcome: .followed(FeedID(rawValue: existing.feedID))
            )
        }

        let record = StoredPodcastRecord(
            feedID: feedID ?? UUID().uuidString.lowercased(),
            requestedURL: requestedURL.absoluteString,
            effectiveURL: effectiveURL.absoluteString,
            title: podcast.title,
            author: podcast.author,
            podcastDescription: podcast.description,
            artworkURL: podcast.artworkURL?.absoluteString,
            followedOrder: (podcasts.map(\.followedOrder).max() ?? -1) + 1,
            isSubscribed: true
        )
        record.podcastGUID = podcast.guid
        context.insert(record)
        return FollowRecordResult(
            record: record,
            outcome: .followed(FeedID(rawValue: record.feedID))
        )
    }

    /// `feedID` keeps the iPhone's ID for a podcast the watch follows from its catalog. `appending` adds an
    /// older page of episodes after those already stored instead of reordering the feed around it.
    func follow(_ podcast: Podcast, feedID: String? = nil, appending: Bool = false,
                at date: Date = .now) throws -> FollowOutcome {
        let target = try feedTarget(for: podcast)
        let follow = followRecord(
            for: podcast,
            requestedURL: target.requestedURL,
            effectiveURL: target.effectiveURL,
            matching: target.aliases,
            in: target.podcasts,
            feedID: feedID
        )
        let record = follow.record
        // A catalog from the iPhone (`feedID`) relays what the iPhone already accepted.
        let moved = try writeFeed(
            podcast, to: record, target: target, appending: appending, relayed: feedID != nil
        )
        let syncNeeded: Bool
        if case .followed = follow.outcome {
            syncNeeded = try upsertSyncMarker(domain: .subscriptions, entityID: record.feedID, modifiedAt: date)
        } else if moved && record.isSubscribed {
            syncNeeded = try upsertSyncMarker(
                domain: .subscriptions, entityID: record.feedID, modifiedAt: date, advancing: false
            )
        } else {
            syncNeeded = false
        }
        try saveAndPublish(publishLibraryList: true)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .subscriptions))
        }
        return follow.outcome
    }

    /// Stores a podcast the listener previews without following it, so its episodes can play: an unfollowed record
    /// (revision -1: never followed here, so sync doesn't take it for an unfollow) with the feed's episodes, or the
    /// podcast's existing record. Following it later keeps the record, so the listening carries over.
    func storePreview(_ podcast: Podcast) throws -> FeedID {
        let target = try feedTarget(for: podcast)
        let record: StoredPodcastRecord
        if let existing = target.podcasts.first(where: {
            target.aliases.contains($0.requestedURL) || target.aliases.contains($0.effectiveURL)
        }) {
            if existing.isSubscribed { return FeedID(rawValue: existing.feedID) }
            record = existing
        } else {
            record = StoredPodcastRecord(
                feedID: UUID().uuidString.lowercased(),
                requestedURL: target.requestedURL.absoluteString,
                effectiveURL: target.effectiveURL.absoluteString,
                title: podcast.title,
                author: podcast.author,
                podcastDescription: podcast.description,
                artworkURL: podcast.artworkURL?.absoluteString,
                followedOrder: (target.podcasts.map(\.followedOrder).max() ?? -1) + 1,
                isSubscribed: false
            )
            record.localSubscriptionRevision = -1
            record.podcastGUID = podcast.guid
            context.insert(record)
        }
        _ = try writeFeed(podcast, to: record, target: target, appending: false)
        try saveAndPublish()
        return FeedID(rawValue: record.feedID)
    }

    private struct FeedTarget {
        let requestedURL: URL
        let effectiveURL: URL
        /// The feed's addresses and those of records an alias points to: a record matching any is this podcast's.
        let aliases: Set<String>
        let podcasts: [StoredPodcastRecord]
    }

    private func feedTarget(for podcast: Podcast) throws -> FeedTarget {
        guard let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }
        let aliases = Set([requestedURL.absoluteString, effectiveURL.absoluteString])
        let addresses = Array(aliases)
        // Fetched by predicate: the alias table holds one row per episode as well.
        let known = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.kindRaw == "feed" && addresses.contains($0.normalizedURL) }
        ), in: context)
        let aliasTargets = Set(known.map(\.targetID))
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        var matches = podcasts.filter { aliasTargets.contains($0.feedID) }
        if matches.isEmpty && !podcasts.contains(where: {
            aliases.contains($0.requestedURL) || aliases.contains($0.effectiveURL)
        }) {
            // A source's show held under its web page is the one now followed through the proxy, or the reverse.
            // Publishers' feeds are left to `mergeDuplicatePodcasts`.
            let urls = [requestedURL, effectiveURL]
            let originals = Set(urls.compactMap(Self.originalAddress(of:)))
            matches = podcasts.filter { record in
                (podcast.provider != nil || Self.isProxyOnly(record))
                    && (originals.contains(record.requestedURL) || originals.contains(record.effectiveURL)
                        || !Self.addresses(of: record).subtracting([record.requestedURL, record.effectiveURL])
                            .isDisjoint(with: aliases))
            }
        }
        return FeedTarget(
            requestedURL: requestedURL, effectiveURL: effectiveURL,
            aliases: aliases.union(matches.map(\.requestedURL)),
            podcasts: podcasts
        )
    }

    /// The feed's metadata, addresses and episodes, written to its record. True when the record moved to the
    /// proxied address the feed came from.
    private func writeFeed(
        _ podcast: Podcast, to record: StoredPodcastRecord, target: FeedTarget, appending: Bool,
        relayed: Bool = false
    ) throws -> Bool {
        Self.assign(\.title, podcast.title, to: record)
        Self.assign(\.author, podcast.author, to: record)
        Self.assign(\.podcastDescription, podcast.description, to: record)
        Self.assign(\.artworkURL, podcast.artworkURL?.absoluteString, to: record)
        Self.assign(\.websiteURL, podcast.websiteURL?.absoluteString, to: record)
        Self.assign(\.categoriesData, try JSONEncoder().encode(podcast.categories), to: record)
        Self.assign(\.copyright, podcast.copyright, to: record)
        // Only the proxy marks its shows: a publisher's own feed must not lock itself out with the marker.
        let proxied = Self.originalAddress(of: target.effectiveURL) != nil
        Self.assign(\.provider, proxied || relayed ? podcast.provider : nil, to: record)
        // A restored or moved show holds its original address; following it again brings the proxied one.
        let held = record.effectiveURL
        if URL(string: held).flatMap(Self.originalAddress(of:)) == nil {
            try adoptProxiedAddress(record, from: target.effectiveURL)
        }
        try insertAlias(kind: "feed", url: target.requestedURL, feedID: nil, target: record.feedID)
        try insertAlias(kind: "feed", url: target.effectiveURL, feedID: nil, target: record.feedID)
        try upsert(podcast.episodes, feedID: record.feedID, language: podcast.language, appending: appending)
        return record.effectiveURL != held
    }

    func setQueue(_ episodeIDs: [EpisodeID]) throws {
        try savePlaybackMetadata(PlaybackSessionMetadata(
            queue: episodeIDs, rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline, sleepEndEpisode: snapshot.sleepEndEpisode,
            pausedAt: snapshot.pausedAt
        ))
    }

    func savePlaybackMetadata(_ metadata: PlaybackSessionMetadata) throws {
        let queue = QueueState(current: snapshot.current, upcoming: metadata.queue).upcoming
        if let end = metadata.sleepEndEpisode, try episodeRecord(stableID: Self.episodeIDString(end)) == nil {
            throw LibraryStoreError.unknownEpisode(end)
        }
        try storeQueuePositions(queue)
        let playback = try playbackRecord()
        playback.rate = metadata.rate.isFinite && metadata.rate > 0 ? metadata.rate : 1
        playback.sleepDeadline = metadata.sleepDeadline
        playback.sleepEndEpisodeKey = metadata.sleepEndEpisode.map(Self.episodeIDString)
        playback.pausedAt = metadata.pausedAt
        try saveAndPublish(publishSnapshot: true)
    }

    /// Fetches one episode by its unique key instead of loading every episode.
    private func episodeRecord(stableID: String?) throws -> StoredEpisodeRecord? {
        guard let stableID else { return nil }
        var descriptor = FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { $0.stableID == stableID })
        descriptor.fetchLimit = 1
        return try fetch(descriptor, in: context).first
    }

    /// Stores the queue order on its episodes. Only the queued episodes and those queued before are read, and
    /// only positions that move are written: an assignment marks a record changed even with the same value.
    private func storeQueuePositions(_ queue: [EpisodeID]) throws {
        let keys = queue.map(Self.episodeIDString)
        let queued = try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { keys.contains($0.stableID) }
        ), in: context)
        let found = Set(queued.map(\.stableID))
        for (item, key) in zip(queue, keys) where !found.contains(key) {
            throw LibraryStoreError.unknownEpisode(item)
        }
        let positions = Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let previouslyQueued = try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.queuePosition != nil }
        ), in: context)
        for record in previouslyQueued + queued where record.queuePosition != positions[record.stableID] {
            record.queuePosition = positions[record.stableID]
        }
    }

    private func playbackRecord() throws -> StoredPlaybackRecord {
        if let record = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first {
            return record
        }
        let record = StoredPlaybackRecord()
        context.insert(record)
        return record
    }

    /// `position` is where the player starts when that isn't the stored progress (an interrupted episode resumed
    /// from Up Next), so relaunch restores the session there too.
    func selectPlaybackEpisode(_ episodeID: EpisodeID?, position: TimeInterval? = nil) throws -> PlaybackSelection? {
        let key = episodeID.map(Self.episodeIDString)
        let record = try episodeRecord(stableID: key)
        if let episodeID, record == nil { throw LibraryStoreError.unknownEpisode(episodeID) }
        let playback = try playbackRecord()
        if playback.currentEpisodeKey != key {
            playback.currentEpisodeKey = key
            playback.sessionRevision += 1
            playback.didReachEnd = false
            playback.pausedAt = nil
            playback.position = position ?? record?.progress ?? 0
        }
        try saveAndPublish()
        guard let episodeID, let record,
              let passID = UUID(uuidString: record.listenPassID ?? "") else { return nil }
        return PlaybackSelection(
            token: PlaybackSessionToken(
                episodeID: episodeID, sessionRevision: playback.sessionRevision,
                controlRevision: record.controlRevision, passID: passID
            ),
            position: record.progress, didReachEnd: playback.didReachEnd
        )
    }

    /// Where a relaunch restores the current episode, after the player moved it without listening here.
    func moveSession(of episodeID: EpisodeID, to position: TimeInterval) throws {
        let playback = try playbackRecord()
        guard playback.currentEpisodeKey == Self.episodeIDString(episodeID), playback.position != position else { return }
        playback.position = position
        playback.didReachEnd = false
        try saveAndPublish()
    }

    func savePlaybackCheckpoint(_ checkpoint: PlaybackCheckpoint, metadata: PlaybackSessionMetadata) throws {
        let playback = try playbackRecord()
        let key = Self.episodeIDString(checkpoint.token.episodeID)
        let record = try episodeRecord(stableID: key)
        let valid = playback.currentEpisodeKey == key
            && playback.sessionRevision == checkpoint.token.sessionRevision
            && record?.controlRevision == checkpoint.token.controlRevision
            && record?.listenPassID == checkpoint.token.passID.uuidString
        if valid, let record {
            let duration = checkpoint.mediaDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            if let duration { record.observedDuration = duration }
            let old = Self.listeningState(record)
            let actual = ProgressRules.clampedPosition(checkpoint.position, duration: duration ?? record.observedDuration)
            let wireDate = Self.nextLocalWireDate(for: record, at: checkpoint.occurredAt)
            let state: ListeningState
            if checkpoint.reason == .seek {
                state = ListeningRules.seek(old, position: actual, duration: duration ?? record.observedDuration, at: wireDate)
                playback.didReachEnd = false
            } else {
                state = ListeningRules.checkpoint(
                    old, position: actual, duration: duration ?? record.observedDuration,
                    at: wireDate, ended: checkpoint.reason == .ended
                )
                if checkpoint.reason == .ended { playback.didReachEnd = true }
            }
            Self.updateListening(record, state: state)
            playback.position = actual
            playback.pausedAt = checkpoint.reason == .pause ? checkpoint.occurredAt : metadata.pausedAt
            if checkpoint.reason == .ended && duration == nil && actual > 0 {
                record.observedDuration = actual
            }
            if old != state {
                record.lastListenedAt = checkpoint.occurredAt
                record.lastLocalWireTimestamp = Int(wireDate.timeIntervalSince1970)
                try enqueueListeningIntent(record, kind: checkpoint.reason == .ended ? "completion" : "checkpoint", at: wireDate)
                listeningChanges.append(EpisodeListeningChange(
                    episodeID: checkpoint.token.episodeID, origin: .checkpoint,
                    oldControlRevision: record.controlRevision, newControlRevision: record.controlRevision,
                    oldState: old, newState: state
                ))
                syncRequests.append(LibrarySyncRequest(domain: .playback))
            }
        }
        let queue = QueueState(current: snapshot.current, upcoming: metadata.queue).upcoming
        try storeQueuePositions(queue)
        playback.rate = metadata.rate.isFinite && metadata.rate > 0 ? metadata.rate : 1
        playback.sleepDeadline = metadata.sleepDeadline
        playback.sleepEndEpisodeKey = metadata.sleepEndEpisode.map(Self.episodeIDString)
        if valid && [.pause, .background, .switchEpisode, .ended].contains(checkpoint.reason),
           let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
           let generation = UUID(uuidString: account.generation) {
            // Only actions held back for this episode can be released, so the pass stays within its podcast.
            _ = try applyRemoteActions(
                [], generation: generation, serverTime: nil, activeEpisodeID: nil,
                releasingPlaybackBoundaryFor: checkpoint.token.episodeID,
                scopedTo: checkpoint.token.episodeID.feedID.rawValue
            )
        }
        try saveAndPublish(publishLibraryList: valid)
    }

    func beginListeningPass(_ episodeID: EpisodeID, at date: Date) throws -> ListeningState {
        let key = Self.episodeIDString(episodeID)
        guard let record = try episodeRecord(stableID: key) else { throw LibraryStoreError.unknownEpisode(episodeID) }
        let old = Self.listeningState(record)
        let state = ListeningRules.beginPass(old, passID: UUID(), at: Self.nextLocalWireDate(for: record, at: date))
        Self.updateListening(record, state: state)
        record.lastLocalWireTimestamp = Int(state.updatedAt!.timeIntervalSince1970)
        record.controlRevision += 1
        try enqueueListeningIntent(record, kind: "reset", at: state.updatedAt ?? date)
        let playback = try playbackRecord()
        if playback.currentEpisodeKey == key {
            playback.sessionRevision += 1
            playback.position = 0
            playback.didReachEnd = false
        }
        try saveAndPublish(publishLibraryList: true)
        listeningChanges.append(EpisodeListeningChange(
            episodeID: episodeID, origin: .localExplicit,
            oldControlRevision: record.controlRevision - 1, newControlRevision: record.controlRevision,
            oldState: old, newState: state
        ))
        syncRequests.append(LibrarySyncRequest(domain: .playback))
        return state
    }

    func recordMediaDuration(_ duration: TimeInterval, for episodeID: EpisodeID) throws {
        guard duration.isFinite && duration > 0 else { return }
        let key = Self.episodeIDString(episodeID)
        guard let record = try episodeRecord(stableID: key) else { throw LibraryStoreError.unknownEpisode(episodeID) }
        record.observedDuration = duration
        record.progress = min(record.progress, duration)
        try promoteCompletionIntent(for: record)
        try saveAndPublish()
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
        guard let record = try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        ), in: context).first else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        let hadFile = record.downloadRelativePath != nil
        Self.assign(\.downloadRelativePath, metadata?.relativePath, to: record)
        Self.assign(\.downloadByteCount, metadata?.byteCount, to: record)
        let hasFile = metadata != nil
        if hadFile != hasFile {
            try enqueueEpisodeFileAction(record, action: hasFile ? "download" : "delete", at: .now)
        }
        try saveAndPublish()
    }

    /// Stores chapters made from the episode's transcript; `[]` records that the transcript gave none.
    func setGeneratedChapters(_ chapters: [Chapter], origin: ChapterOrigin, for episodeID: EpisodeID) throws {
        let data = try Self.listEncoder().encode(chapters)
        guard let record = try episodeRecord(stableID: Self.episodeIDString(episodeID)) else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }
        guard record.generatedChaptersData != data || record.generatedChaptersOrigin != origin.rawValue else { return }
        if record.generatedChaptersData != data { record.generatedChaptersData = data }
        if record.generatedChaptersOrigin != origin.rawValue { record.generatedChaptersOrigin = origin.rawValue }
        try saveAndPublish()
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) throws {
        let episodeKey = Self.episodeIDString(episodeID)
        guard let record = try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        ), in: context).first else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        let old = Self.listeningState(record)
        let now = Date()
        let state = ListeningRules.setPlayed(
            old, isPlayed: isPlayed, at: Self.nextLocalWireDate(for: record, at: now)
        )
        Self.updateListening(record, state: state)
        record.lastLocalWireTimestamp = Int(state.updatedAt!.timeIntervalSince1970)
        record.controlRevision += 1
        let playback = try playbackRecord()
        if playback.currentEpisodeKey == episodeKey && !isPlayed {
            playback.sessionRevision += 1
            playback.position = 0
            playback.didReachEnd = false
        }
        try enqueueListeningIntent(record, kind: isPlayed ? "completion" : "reset", at: state.updatedAt ?? now)
        try saveAndPublish(publishLibraryList: true)
        listeningChanges.append(EpisodeListeningChange(
            episodeID: episodeID, origin: .localExplicit,
            oldControlRevision: record.controlRevision - 1, newControlRevision: record.controlRevision,
            oldState: old, newState: state
        ))
        syncRequests.append(LibrarySyncRequest(domain: .playback))
    }

    /// The active player owns its cursor. Defer incoming state until its playback boundary.
    func applyCompanionListening(_ update: CompanionListeningUpdate, activeEpisodeID: EpisodeID?) throws -> Bool {
        guard activeEpisodeID != update.episodeID else { return false }
        let key = Self.episodeIDString(update.episodeID)
        guard let record = try episodeRecord(stableID: key) else { return false }
        let old = Self.listeningState(record)
        guard let next = CompanionListeningRules.merge(local: old, incoming: update.state) else { return true }
        let changedPass = next.passID != old.passID
        Self.updateListening(record, state: next)
        record.lastLocalWireTimestamp = max(
            record.lastLocalWireTimestamp, Int(next.updatedAt!.timeIntervalSince1970)
        )
        if changedPass {
            record.controlRevision += 1
        }
        let playback = try playbackRecord()
        if playback.currentEpisodeKey == key {
            playback.position = next.position
            if changedPass {
                playback.sessionRevision += 1
                playback.didReachEnd = false
            }
        }
        if try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first != nil {
            let kind = changedPass ? "reset" : next.isPlayed && !old.isPlayed ? "completion" : "checkpoint"
            try enqueueListeningIntent(record, kind: kind, at: next.updatedAt!)
            // The gPodder outbox has whole-second timestamps. Keep the original
            // companion cursor precision for stale/duplicate reconciliation.
            Self.updateListening(record, state: next)
            syncRequests.append(LibrarySyncRequest(domain: .playback))
        }
        listeningChanges.append(EpisodeListeningChange(
            episodeID: update.episodeID, origin: .companion,
            oldControlRevision: record.controlRevision - (changedPass ? 1 : 0),
            newControlRevision: record.controlRevision, oldState: old, newState: next
        ))
        try saveAndPublish(publishLibraryList: true)
        return true
    }

    /// The iPhone's recent window for the watch: each followed podcast's newest episodes, plus the queue, the
    /// current episode and recently started ones. Each feed is fetched by predicate with a limit.
    func companionCatalog(perFeed limit: Int) throws -> CompanionCatalog {
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.isSubscribed == true },
            sortBy: [SortDescriptor(\.followedOrder)]
        ), in: context)
        var started = FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.progress > 0 },
            sortBy: [SortDescriptor(\.lastListenedAt, order: .reverse)]
        )
        started.fetchLimit = 30
        var extra = try fetch(started, in: context).filter { $0.playedState != true }
        extra += try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.queuePosition != nil }
        ), in: context)
        if let current = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first?.currentEpisodeKey,
           let record = try episodeRecord(stableID: current) {
            extra.append(record)
        }
        let extraByFeed = Dictionary(grouping: extra, by: \.feedID)
        let feeds = try podcasts.compactMap { podcast -> CompanionCatalog.Feed? in
            let key = podcast.feedID
            var newest = FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { $0.feedID == key },
                sortBy: [SortDescriptor(\.publicationDate, order: .reverse)]
            )
            newest.fetchLimit = limit
            var seen = Set<String>()
            let records = (try fetch(newest, in: context) + (extraByFeed[key] ?? []))
                .filter { seen.insert($0.stableID).inserted }
            return Self.companionFeed(podcast, episodes: records)
        }
        return CompanionCatalog(feeds: feeds, complete: true)
    }

    /// One podcast's episodes older than `date`, for the watch's "Load more".
    func companionPage(feedID: FeedID, before date: Date, limit: Int) throws -> CompanionCatalog {
        let key = feedID.rawValue
        var podcast = FetchDescriptor<StoredPodcastRecord>(predicate: #Predicate { $0.feedID == key })
        podcast.fetchLimit = 1
        guard let record = try fetch(podcast, in: context).first else { return CompanionCatalog(feeds: [], complete: false) }
        let undated = Date.distantPast
        var older = FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.feedID == key && ($0.publicationDate ?? undated) < date },
            sortBy: [SortDescriptor(\.publicationDate, order: .reverse)]
        )
        older.fetchLimit = limit
        let feed = Self.companionFeed(record, episodes: try fetch(older, in: context))
        return CompanionCatalog(feeds: feed.map { [$0] } ?? [], complete: false)
    }

    /// Brings the iPhone's catalog into the watch library under the iPhone's feed IDs. A complete catalog also
    /// unfollows what the iPhone no longer follows.
    func importCompanionCatalog(_ catalog: CompanionCatalog, activeEpisodeID: EpisodeID?) throws {
        for feed in catalog.feeds {
            _ = try follow(feed.podcast, feedID: feed.feedID.rawValue, appending: !catalog.complete)
            for (guid, state) in feed.listening {
                let update = CompanionListeningUpdate(episodeID: EpisodeID(feedID: feed.feedID, guid: guid), state: state)
                _ = try applyCompanionListening(update, activeEpisodeID: activeEpisodeID)
            }
        }
        guard catalog.complete else { return }
        let kept = Set(catalog.feeds.map(\.feedID.rawValue))
        let followed = try fetch(FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.isSubscribed == true }
        ), in: context)
        for record in followed where !kept.contains(record.feedID) {
            try unfollow(feedID: FeedID(rawValue: record.feedID))
        }
    }

    /// Removes stored episodes outside `window`, except ones with a download, the current episode, queued ones,
    /// `activeEpisodeID` and ones started and not played. Local storage only: nothing is queued for the server.
    func pruneEpisodes(keeping window: Set<EpisodeID>, activeEpisodeID: EpisodeID?) throws -> Int {
        // The published snapshot lists every stored episode, so the candidates come from memory and each feed
        // is fetched by predicate, never by scanning the episode table.
        var candidates: [FeedID: Set<String>] = [:]
        for episode in snapshot.episodes where !window.contains(episode.id) && episode.id != activeEpisodeID {
            candidates[episode.id.feedID, default: []].insert(Self.episodeIDString(episode.id))
        }
        guard !candidates.isEmpty else { return 0 }
        let current = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first?.currentEpisodeKey
        var removed: [String: Set<String>] = [:]
        for (feedID, keys) in candidates {
            let feed = feedID.rawValue
            for record in try fetch(FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context)
            where keys.contains(record.stableID) && record.downloadRelativePath == nil
                && record.queuePosition == nil && record.stableID != current
                && !(record.progress > 0 && record.playedState != true) {
                removed[feed, default: []].insert(record.stableID)
                context.delete(record)
            }
        }
        guard !removed.isEmpty else { return 0 }
        for (feed, keys) in removed {
            for alias in try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context) where alias.kindRaw == "episode" && keys.contains(alias.targetID) {
                context.delete(alias)
            }
        }
        try saveAndPublish()
        return removed.values.reduce(0) { $0 + $1.count }
    }

    /// For podcasts that aren't followed: deletes episodes the listener never listened to, downloaded or queued,
    /// and a podcast that was only previewed once none of its episodes are left. Returns the episodes deleted.
    func purgeUnfollowed() throws -> Int {
        var feeds = Set(snapshot.unfollowedPodcasts.keys.map(\.rawValue))
        let followed = Set(snapshot.podcasts.map(\.feedID.rawValue))
        for episode in snapshot.episodes where !followed.contains(episode.id.feedID.rawValue) {
            feeds.insert(episode.id.feedID.rawValue)
        }
        guard !feeds.isEmpty else { return 0 }
        let current = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first?.currentEpisodeKey
        var removed: [String: Set<String>] = [:]
        var deleted = false
        for feed in feeds {
            var remaining = 0
            for record in try fetch(FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context) {
                if record.downloadRelativePath == nil && record.queuePosition == nil && record.stableID != current
                    && record.progress <= 0 && record.furthestProgress <= 0 && record.playedState != true
                    && record.lastListenedAt == nil && record.lastLocalExplicitAt == nil {
                    removed[feed, default: []].insert(record.stableID)
                    context.delete(record)
                } else {
                    remaining += 1
                }
            }
            let aliases = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context)
            let keys = removed[feed] ?? []
            for alias in aliases where alias.kindRaw == "episode" && keys.contains(alias.targetID) {
                context.delete(alias)
            }
            guard remaining == 0 else { continue }
            for podcast in try fetch(FetchDescriptor<StoredPodcastRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context) where !podcast.isSubscribed && podcast.localSubscriptionRevision < 0 {
                context.delete(podcast)
                for alias in try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                    predicate: #Predicate { $0.kindRaw == "feed" && $0.targetID == feed }
                ), in: context) {
                    context.delete(alias)
                }
                deleted = true
            }
        }
        guard deleted || !removed.isEmpty else { return 0 }
        try saveAndPublish()
        return removed.values.reduce(0) { $0 + $1.count }
    }

    /// Applies artifact links a FeedHouse proxy announced: transcripts, chapters, segments, duration and the
    /// length of the file their times belong to, of the matching episodes (by guid, then enclosure). Unknown feeds
    /// and episodes are skipped; the next feed refresh brings them. Returns how many episodes changed.
    func applyProxyArtifacts(_ updates: [ProxyEpisodeArtifacts]) throws -> Int {
        guard !updates.isEmpty else { return 0 }
        let encoder = Self.listEncoder()
        var changed = 0
        for (address, entries) in Dictionary(grouping: updates, by: \.feed) {
            guard let url = FeedURLNormalizer.normalize(address),
                  let podcast = try podcastRecord(matching: url) else { continue }
            let feed = podcast.feedID
            let records = try fetch(FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { $0.feedID == feed }
            ), in: context)
            var byGUID: [String: StoredEpisodeRecord] = [:]
            var byEnclosure: [String: StoredEpisodeRecord] = [:]
            for record in records {
                byGUID[record.guid] = record
                let enclosure = FeedURLNormalizer.normalize(record.enclosureURL)?.absoluteString ?? record.enclosureURL
                byEnclosure[enclosure] = byEnclosure[enclosure] ?? record
            }
            for entry in entries {
                let record = entry.guid.flatMap { byGUID[$0] }
                    ?? entry.enclosure.flatMap { raw in
                        byEnclosure[FeedURLNormalizer.normalize(raw)?.absoluteString ?? raw]
                    }
                guard let record else { continue }
                let before = (
                    record.transcriptsData, record.chaptersURL, record.segmentsURL, record.duration,
                    record.fileTimelineSize
                )
                if !entry.transcripts.isEmpty {
                    let links = entry.transcripts.compactMap { item -> TranscriptLink? in
                        URL(string: item.url).map { TranscriptLink(url: $0, mimeType: item.type) }
                    }
                    let ordered = links.enumerated().sorted { lhs, rhs in
                        let left = lhs.element.format?.rawValue ?? Int.max
                        let right = rhs.element.format?.rawValue ?? Int.max
                        return (left, lhs.offset) < (right, rhs.offset)
                    }.map(\.element)
                    if !ordered.isEmpty { Self.assign(\.transcriptsData, try encoder.encode(ordered), to: record) }
                }
                if let chapters = entry.chapters { Self.assign(\.chaptersURL, chapters, to: record) }
                if let segments = entry.segments { Self.assign(\.segmentsURL, segments, to: record) }
                if let duration = entry.duration, ProgressRules.hasKnownDuration(duration) { Self.assign(\.duration, duration, to: record) }
                Self.assign(\.fileTimelineSize, entry.fileTimelineSize, to: record)
                if before != (
                    record.transcriptsData, record.chaptersURL, record.segmentsURL, record.duration,
                    record.fileTimelineSize
                ) {
                    changed += 1
                }
            }
        }
        guard changed > 0 else { return 0 }
        try saveAndPublish()
        return changed
    }

    /// The watch shows a plain-text description, so show notes travel without markup, chapters and transcripts.
    private static let companionDescriptionLimit = 1_500

    private static func companionFeed(
        _ podcast: StoredPodcastRecord, episodes records: [StoredEpisodeRecord]
    ) -> CompanionCatalog.Feed? {
        guard let requestedURL = URL(string: podcast.requestedURL),
              let effectiveURL = URL(string: podcast.effectiveURL) else { return nil }
        let decoder = JSONDecoder()
        let episodes = records.compactMap { record -> Episode? in
            guard let enclosureURL = URL(string: record.enclosureURL) else { return nil }
            return Episode(
                guid: record.guid, title: record.title, author: record.author,
                description: CompanionCatalog.plainText(record.episodeDescription, limit: Self.companionDescriptionLimit),
                enclosureURL: enclosureURL,
                publicationDate: record.publicationDate, duration: record.duration,
                artworkURL: record.artworkURL.flatMap(URL.init(string:)),
                episodeType: record.episodeTypeRaw.flatMap(EpisodeType.init(rawValue:))
            )
        }
        let listening = records.filter { $0.listeningUpdatedAt != nil }.map { ($0.guid, listeningState($0)) }
        return CompanionCatalog.Feed(
            feedID: FeedID(rawValue: podcast.feedID),
            podcast: Podcast(
                requestedURL: requestedURL, effectiveURL: effectiveURL, title: podcast.title,
                author: podcast.author,
                description: CompanionCatalog.plainText(podcast.podcastDescription, limit: Self.companionDescriptionLimit),
                artworkURL: podcast.artworkURL.flatMap(URL.init(string:)),
                websiteURL: podcast.websiteURL.flatMap(URL.init(string:)),
                categories: podcast.categoriesData.flatMap { try? decoder.decode([PodcastCategory].self, from: $0) } ?? [],
                copyright: podcast.copyright, declaredGUID: podcast.podcastGUID,
                language: records.first?.language, episodes: episodes
            ),
            listening: Dictionary(listening, uniquingKeysWith: { first, _ in first })
        )
    }

    /// `stored` is the feed's episodes when the caller already fetched them, so a refresh reads them once.
    @discardableResult
    private func upsert(
        _ episodes: [Episode], feedID: String, language: String?, appending: Bool = false,
        stored: [StoredEpisodeRecord]? = nil
    ) throws -> [StoredEpisodeRecord] {
        var records = try stored ?? fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.feedID == feedID }
        ), in: context)
        let existing = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let aliases = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.feedID == feedID }
        ), in: context)
        let enclosureAliases = Set(aliases
            .filter { $0.kindRaw == "episode" }
            .map { $0.targetID + "|" + $0.normalizedURL })
        var knownAliases = Set(aliases.map(\.stableID))
        let chapterEncoder = Self.listEncoder()
        var blockedCompletions: [String: [StoredSyncMarkerRecord]]?
        // An appended page is older than everything stored, so it numbers after the stored episodes.
        let appendOrder = appending ? (records.map(\.sourceOrder).max() ?? -1) + 1 + episodes.count : 0

        for (sourceOrder, episode) in episodes.enumerated() {
            let episodeID = EpisodeID(feedID: FeedID(rawValue: feedID), guid: episode.guid)
            let stableID = Self.episodeIDString(episodeID)
            let record = existing[stableID] ?? StoredEpisodeRecord()
            if existing[stableID] == nil {
                context.insert(record)
                records.append(record)
                record.listenPassID = UUID().uuidString
            }

            // Fields are written only when they differ: an assignment marks the record changed even with the
            // same value, and a refresh would then save every episode of the feed.
            Self.assign(\.stableID, stableID, to: record)
            Self.assign(\.feedID, feedID, to: record)
            Self.assign(\.guid, episode.guid, to: record)
            Self.assign(\.title, episode.title, to: record)
            Self.assign(\.author, episode.author, to: record)
            Self.assign(\.episodeDescription, episode.description, to: record)
            let suppliedEnclosure = episode.enclosureURL.absoluteString
            if existing[stableID] == nil || record.enclosureURL == suppliedEnclosure
                || !enclosureAliases.contains(stableID + "|" + suppliedEnclosure) {
                Self.assign(\.enclosureURL, suppliedEnclosure, to: record)
            }
            // A refetch that omits <pubDate> must not erase the date an earlier fetch supplied.
            Self.assign(\.publicationDate, episode.publicationDate ?? record.publicationDate, to: record)
            if ProgressRules.hasKnownDuration(episode.duration) || !ProgressRules.hasKnownDuration(record.duration) {
                Self.assign(\.duration, episode.duration, to: record)
            }
            try promoteCompletionIntent(for: record, blocked: &blockedCompletions)
            Self.assign(\.artworkURL, episode.artworkURL?.absoluteString, to: record)
            // Counted from the feed's end, so episodes prepended by a refresh leave the others' order untouched
            // and only the new rows are written.
            Self.assign(\.sourceOrder, sourceOrder - episodes.count + appendOrder, to: record)
            Self.assign(\.chaptersData, try chapterEncoder.encode(episode.chapters), to: record)
            // An episode a proxy timed on a file keeps the artifacts its updates announced: the feed's tags carry
            // no length, so they only fill what the updates left empty.
            let proxyTimed = record.fileTimelineSize != nil
            if !proxyTimed || record.transcriptsData == nil {
                Self.assign(
                    \.transcriptsData,
                    episode.transcripts.isEmpty ? nil : try chapterEncoder.encode(episode.transcripts),
                    to: record
                )
            }
            Self.assign(\.language, language, to: record)
            Self.assign(\.episodeTypeRaw, episode.episodeType?.rawValue, to: record)
            if !proxyTimed || record.segmentsURL == nil {
                Self.assign(\.segmentsURL, episode.segmentsURL?.absoluteString, to: record)
            }
            if !proxyTimed || record.chaptersURL == nil {
                Self.assign(\.chaptersURL, episode.chaptersURL?.absoluteString, to: record)
            }
            insertAlias(
                kind: "episode", url: episode.enclosureURL,
                feedID: feedID, target: stableID, known: &knownAliases
            )
        }
        // Episodes the feed no longer lists follow its current ones, in the order they already had. The feed's
        // own episodes are numbered below zero, so these never interleave with them, and they keep their
        // numbers from one refresh to the next.
        if appending { return records }
        let listed = Set(episodes.map { Self.episodeIDString(EpisodeID(feedID: FeedID(rawValue: feedID), guid: $0.guid)) })
        let dropped = existing.values
            .filter { !listed.contains($0.stableID) }
            .sorted { ($0.sourceOrder, $0.guid) < ($1.sourceOrder, $1.guid) }
        for (order, record) in dropped.enumerated() {
            Self.assign(\.sourceOrder, order, to: record)
        }
        return records
    }
    /// Encodes stored lists with sorted keys: without them the key order varies between calls, so equal values
    /// would compare as changed and be written again.
    private static func listEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    /// Writes only a differing value: an assignment marks a record changed even with the same value.
    private static func assign<Record: PersistentModel, Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<Record, Value>, _ value: Value, to record: Record
    ) {
        if record[keyPath: keyPath] != value { record[keyPath: keyPath] = value }
    }

    private func podcastRecord(matching podcastURL: URL) throws -> StoredPodcastRecord? {
        let address = podcastURL.absoluteString
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        if let record = podcasts.first(where: { $0.requestedURL == address || $0.effectiveURL == address }) {
            return record
        }
        let aliases = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.kindRaw == "feed" }
        ), in: context)
        let alias = aliases.first { $0.normalizedURL == address }
        if let record = podcasts.first(where: { $0.feedID == alias?.targetID }) { return record }
        // A proxied address names the podcast its original address names.
        guard let original = Self.originalAddress(of: podcastURL) else { return nil }
        if let record = podcasts.first(where: { Self.addresses(of: $0).contains(original) }) { return record }
        // Merged podcasts keep the addresses of the others as aliases, each perhaps under an earlier token.
        let targets = Set(aliases.filter { Self.original(ofAlias: $0) == original }.map(\.targetID))
        return podcasts.first { targets.contains($0.feedID) }
    }

    private static func original(ofAlias alias: SchemaV6.StoredURLAliasRecord) -> String? {
        URL(string: alias.normalizedURL).flatMap(originalAddress(of:)) ?? alias.normalizedURL
    }

    /// The normalized original address behind a proxied feed URL; nil for any other URL.
    private static func originalAddress(of url: URL) -> String? {
        ProxiedFeedURL.original(of: url).flatMap(FeedURLNormalizer.normalize)?.absoluteString
    }

    /// A podcast's own addresses, and the originals behind any that is proxied.
    private static func addresses(of record: StoredPodcastRecord) -> Set<String> {
        let own = [record.requestedURL, record.effectiveURL]
        return Set(own + own.compactMap { URL(string: $0).flatMap(originalAddress(of:)) })
    }

    /// Points a podcast at the address the sync server lists for it, keeping its identity: same record, so
    /// episodes, history, downloads and settings stay attached. The old address stays an alias.
    private func repointFeed(_ record: StoredPodcastRecord, to url: URL) throws {
        // Without a stored guid the identity would follow the address.
        if record.podcastGUID == nil, let old = URL(string: record.effectiveURL) {
            record.podcastGUID = PodcastGUID.derived(from: old)
        }
        try insertAlias(kind: "feed", url: url, feedID: nil, target: record.feedID)
        Self.assign(\.effectiveURL, url.absoluteString, to: record)
    }

    /// Switches a podcast the server lists by a proxied address to that address, fetched next time.
    private func adoptProxiedAddress(_ record: StoredPodcastRecord, from url: URL) throws {
        guard ProxiedFeedURL.original(of: url) != nil, let normalized = FeedURLNormalizer.normalize(url),
              record.effectiveURL != normalized.absoluteString else { return }
        try repointFeed(record, to: normalized)
        Self.assign(\.etag, nil, to: record)
        Self.assign(\.lastModified, nil, to: record)
        Self.assign(\.nextFeedAttemptAt, nil, to: record)
    }

    /// The proxied address a podcast holds, if any.
    private static func proxiedURL(of record: StoredPodcastRecord) -> URL? {
        for raw in [record.effectiveURL, record.requestedURL] {
            if let url = URL(string: raw), originalAddress(of: url) != nil { return url }
        }
        return nil
    }

    private static func podcastGUID(of record: StoredPodcastRecord) -> String {
        record.podcastGUID ?? URL(string: record.effectiveURL).map(PodcastGUID.derived(from:)) ?? record.feedID
    }

    /// The guid the feed declared itself. The record stores `podcast.guid`, which falls back to a guid derived from
    /// the feed address, so a stored guid that is derived from one of the podcast's own addresses doesn't count.
    private static func declaredGUID(of record: StoredPodcastRecord) -> String? {
        guard let stored = record.podcastGUID else { return nil }
        let derived = addresses(of: record).compactMap { URL(string: $0).map(PodcastGUID.derived(from:)) }
        return derived.contains(stored) ? nil : stored
    }

    /// Merges podcasts that are one show: they declare the same guid, or the address one resolved to (or the
    /// original behind it) is an address of the other. This is how stubs created for proxied addresses before the
    /// migration meet the podcast they stand for, and how two proxied addresses of one show meet.
    /// The one kept is the one with local listening, downloads or Up Next rows, else a podcast under its own
    /// address, else the earlier one. The others merge into it only when they are subscribed and have none of
    /// that: their episodes go, the kept podcast is subscribed if one was, and it takes a merged one's proxied address
    /// when it holds none, or one the server doesn't list or that has an earlier token. Podcasts with local data on
    /// both sides are left alone. Nothing is uploaded for a merged podcast the server lists: its address now belongs
    /// to the kept one.
    private func mergeDuplicatePodcasts() throws {
        guard let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
              let generation = UUID(uuidString: account.generation) else { return }
        let records = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        guard records.count > 1 else { return }
        var parent = Array(records.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        func join(_ first: Int, _ second: Int) { parent[root(first)] = root(second) }
        var holders: [String: Int] = [:]
        // Every podcast's stored guid can be matched; a podcast joins one only through a guid its own feed declared.
        // So DOU's old address, whose feed now carries the guid derived from libsyn's final URL, joins the libsyn copy,
        // while two derived guids only meet when their addresses are already equal.
        var guidHolders: [String: [Int]] = [:]
        for (index, record) in records.enumerated() {
            for key in Self.addresses(of: record) where holders[key] == nil { holders[key] = index }
            guidHolders[Self.podcastGUID(of: record), default: []].append(index)
        }
        for (index, record) in records.enumerated() {
            var own: Set<String> = [record.effectiveURL]
            if let original = URL(string: record.effectiveURL).flatMap(Self.originalAddress(of:)) { own.insert(original) }
            for key in own { if let other = holders[key], other != index { join(index, other) } }
            if let guid = Self.declaredGUID(of: record) {
                for other in guidHolders[guid] ?? [] where other != index { join(index, other) }
            }
        }
        var components: [Int: [StoredPodcastRecord]] = [:]
        for (index, record) in records.enumerated() { components[root(index), default: []].append(record) }
        let related = components.values.filter { $0.count > 1 && $0.contains { $0.isSubscribed } }
            .sorted { ($0.map(\.followedOrder).min() ?? 0) < ($1.map(\.followedOrder).min() ?? 0) }
        guard !related.isEmpty else { return }
        let current = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first?.currentEpisodeKey
        var markers: [StoredSyncMarkerRecord]?
        var merged = false
        for members in related {
            var episodesByFeed: [String: [StoredEpisodeRecord]] = [:]
            for member in members {
                let feed = member.feedID
                episodesByFeed[feed] = try fetch(FetchDescriptor<StoredEpisodeRecord>(
                    predicate: #Predicate { $0.feedID == feed }
                ), in: context)
            }
            // Computed up front so the sort below captures only a set of IDs, not the records.
            let untouchedFeeds = Set(members.map(\.feedID).filter { feed in
                (episodesByFeed[feed] ?? []).allSatisfy {
                    $0.downloadRelativePath == nil && $0.queuePosition == nil && $0.stableID != current
                        && $0.progress <= 0 && $0.furthestProgress <= 0 && $0.playedState == nil
                        && $0.lastListenedAt == nil && $0.lastLocalExplicitAt == nil
                }
            })
            func isStub(_ record: StoredPodcastRecord) -> Bool {
                URL(string: record.requestedURL).flatMap(Self.originalAddress(of:)) != nil
            }
            let ordered = members.sorted {
                let (first, second) = (untouchedFeeds.contains($0.feedID), untouchedFeeds.contains($1.feedID))
                if first != second { return !first }
                if isStub($0) != isStub($1) { return !isStub($0) }
                return $0.followedOrder < $1.followedOrder
            }
            let survivor = ordered[0]
            let survivorGUID = Self.podcastGUID(of: survivor)
            var adopted = false
            let removable = ordered.dropFirst().filter { $0.isSubscribed && untouchedFeeds.contains($0.feedID) }
            guard !removable.isEmpty else { continue }
            let listed = Set(try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context).filter {
                $0.generation == generation.uuidString && $0.serverSubscribed == true
            }.map(\.feedID))
            // Whether the server lists one of the addresses that become one podcast.
            let isListed = ([survivor] + removable).contains { listed.contains($0.feedID) }
            if markers == nil {
                markers = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context).filter {
                    $0.generation == generation.uuidString
                        && $0.domainRaw == GPodderSyncDomain.subscriptions.rawValue && $0.batchID == nil
                }
            }
            for removed in removable {
                let feed = removed.feedID
                let proxied = Self.proxiedURL(of: removed)
                for episode in episodesByFeed[feed] ?? [] { context.delete(episode) }
                for alias in try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                    predicate: #Predicate { $0.feedID == feed }
                ), in: context) where alias.kindRaw == "episode" {
                    context.delete(alias)
                }
                // The merged podcast's addresses now name the one that stays.
                for alias in try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                    predicate: #Predicate { $0.kindRaw == "feed" && $0.targetID == feed }
                ), in: context) {
                    alias.targetID = survivor.feedID
                }
                for row in try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context)
                where row.generation == generation.uuidString && row.feedID == feed {
                    context.delete(row)
                }
                for row in try fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>(), in: context)
                where row.feedID == feed {
                    context.delete(row)
                }
                for marker in markers ?? [] where marker.entityID == feed { context.delete(marker) }
                let removedGUID = Self.podcastGUID(of: removed)
                // The later one was made for the address the server listed later.
                let isNewer = removed.followedOrder > survivor.followedOrder
                context.delete(removed)
                var changed = false
                if !survivor.isSubscribed {
                    survivor.isSubscribed = true
                    survivor.notificationBaselineReady = false
                    survivor.localSubscriptionChangedAt = nil
                    changed = true
                }
                if !adopted, let proxied {
                    if let held = Self.proxiedURL(of: survivor) {
                        let (isRemovedListed, isHeldListed) = (listed.contains(feed), listed.contains(survivor.feedID))
                        if isRemovedListed != isHeldListed
                            ? isRemovedListed : isNewer && ProxiedFeedURL.rebased(held, onto: proxied) != held {
                            try adoptProxiedAddress(survivor, from: proxied)
                            adopted = true
                        }
                    } else {
                        try adoptProxiedAddress(survivor, from: proxied)
                        adopted = true
                        changed = true
                    }
                }
                if changed {
                    for marker in markers ?? [] where marker.entityID == survivor.feedID { context.delete(marker) }
                }
                try setServerSubscription(survivor.feedID, membership: isListed, generation: generation)
                if removedGUID != survivorGUID { podcastGUIDMerges[removedGUID] = survivorGUID }
                merged = true
            }
            // The merged podcast's upload went with it, and the server has not taken it.
            if !isListed, try upsertSyncMarker(
                domain: .subscriptions, entityID: survivor.feedID,
                modifiedAt: survivor.localSubscriptionChangedAt ?? .now, advancing: false
            ) {
                syncRequests.append(LibrarySyncRequest(domain: .subscriptions))
            }
        }
        if merged { try saveAndPublish(publishLibraryList: true) }
    }

    private func insertAlias(kind: String, url: URL, feedID: String?, target: String) throws {
        guard let normalized = FeedURLNormalizer.normalize(url)?.absoluteString else { return }
        let identifier = [kind, feedID ?? "", normalized].joined(separator: "|")
        var descriptor = FetchDescriptor<SchemaV6.StoredURLAliasRecord>(predicate: #Predicate { $0.stableID == identifier })
        descriptor.fetchLimit = 1
        var known: Set<String> = try fetch(descriptor, in: context).isEmpty ? [] : [identifier]
        insertAlias(kind: kind, url: url, feedID: feedID, target: target, known: &known)
    }

    /// Checks against `known` instead of fetching every alias, so registering a feed's episodes is linear.
    private func insertAlias(kind: String, url: URL, feedID: String?, target: String, known: inout Set<String>) {
        guard let normalized = FeedURLNormalizer.normalize(url)?.absoluteString else { return }
        let identifier = [kind, feedID ?? "", normalized].joined(separator: "|")
        guard known.insert(identifier).inserted else { return }
        let alias = SchemaV6.StoredURLAliasRecord()
        alias.stableID = identifier
        alias.kindRaw = kind
        alias.normalizedURL = normalized
        alias.feedID = feedID
        alias.targetID = target
        context.insert(alias)
    }

    private func makePodcastStub(url: URL) throws -> StoredPodcastRecord {
        let podcasts = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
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
        try insertAlias(kind: "feed", url: url, feedID: nil, target: record.feedID)
        return record
    }


    private func updateFeedMetadata(
        _ record: StoredPodcastRecord,
        metadata: FeedResponseMetadata
    ) {
        Self.assign(\.etag, metadata.etag, to: record)
        Self.assign(\.lastModified, metadata.lastModified, to: record)
        Self.assign(\.cacheExpiration, metadata.cacheExpiration, to: record)
        Self.assign(\.retryAfter, metadata.retryAfter, to: record)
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
            lastSuccessfulSync: record.lastSuccessfulSync,
            credentialKey: record.credentialKey,
            serverKindRaw: record.serverKindRaw,
            actionCursorSupported: record.actionCursorSupported,
            baselineComplete: record.baselineComplete,
            needsFullRepair: record.needsFullRepair,
            nextExchangeDomainRaw: record.nextExchangeDomainRaw
        )
    }

    private static func nextLocalWireDate(
        for episode: StoredEpisodeRecord, at date: Date
    ) -> Date {
        let seconds = max(Int(date.timeIntervalSince1970), episode.lastLocalWireTimestamp + 1)
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private func enqueueListeningIntent(
        _ episode: StoredEpisodeRecord, kind: String, at date: Date
    ) throws {
        guard let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
              let generation = UUID(uuidString: account.generation),
              let podcast = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
                .first(where: { $0.feedID == episode.feedID }) else { return }
        let wireTime = max(Int(date.timeIntervalSince1970), episode.lastLocalWireTimestamp)
        episode.lastLocalWireTimestamp = wireTime
        episode.listeningUpdatedAt = Date(timeIntervalSince1970: TimeInterval(wireTime))
        if kind != "checkpoint" { episode.lastLocalExplicitAt = episode.listeningUpdatedAt }
        episode.localRevision += 1
        let duration = episode.observedDuration ?? episode.duration
        let total = duration.flatMap { $0.isFinite && $0 > 0 ? Self.wholeSeconds($0) : nil }
        let position: Int?
        if kind == "reset" {
            position = 0
        } else if episode.playedState == true {
            position = total
        } else {
            position = Self.wholeSeconds(episode.furthestProgress)
        }
        guard let addresses = Self.outgoingAddresses(podcast, episode) else { return }
        let action = GPodderEpisodeAction(
            podcast: addresses.podcast, episode: addresses.episode, guid: episode.guid,
            action: "play", timestamp: wireTime,
            position: position, started: total.map { _ in 0 }, total: total,
            device: account.deviceID
        )
        let payload = try JSONEncoder().encode(SyncOutboxEvent(
            version: 1, subscribedURL: nil, isSubscribed: nil, action: action
        ))
        let markers = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
        if kind == "checkpoint" {
            for prior in markers where prior.generation == account.generation
                && prior.domainRaw == GPodderSyncDomain.playback.rawValue
                && prior.entityID == episode.stableID && prior.batchID == nil
                && prior.kindRaw == "checkpoint" && prior.passID == episode.listenPassID {
                context.delete(prior)
            }
        }
        let marker = StoredSyncMarkerRecord(
            markerKey: UUID().uuidString, generation: generation,
            domainRaw: GPodderSyncDomain.playback.rawValue,
            entityID: episode.stableID, modifiedAt: date
        )
        marker.kindRaw = kind
        marker.passID = episode.listenPassID
        marker.localRevision = episode.localRevision
        marker.payloadData = payload
        if kind == "completion" && total == nil { marker.blockedReason = "durationUnavailable" }
        context.insert(marker)
    }

    /// Queues one informational `download`/`delete` action for a subscribed episode on a standard
    /// server. It touches no listening field and requests no sync; the next exchange uploads it.
    private func enqueueEpisodeFileAction(
        _ episode: StoredEpisodeRecord, action kind: String, at date: Date
    ) throws {
        var accountFetch = FetchDescriptor<StoredSyncAccountRecord>()
        accountFetch.fetchLimit = 1
        guard let account = try fetch(accountFetch, in: context).first,
              account.serverKindRaw == GPodderServerKind.standard.rawValue,
              let generation = UUID(uuidString: account.generation) else { return }
        let feedID = episode.feedID
        var podcastFetch = FetchDescriptor<StoredPodcastRecord>(
            predicate: #Predicate { $0.feedID == feedID }
        )
        podcastFetch.fetchLimit = 1
        guard let podcast = try fetch(podcastFetch, in: context).first, podcast.isSubscribed,
              let addresses = Self.outgoingAddresses(podcast, episode) else { return }
        let entity = episode.stableID
        let domain = GPodderSyncDomain.playback.rawValue
        let pending = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(
            predicate: #Predicate { $0.entityID == entity && $0.domainRaw == domain }
        ), in: context)
        for prior in pending where prior.batchID == nil
            && (prior.kindRaw == "download" || prior.kindRaw == "delete") {
            context.delete(prior)
        }
        let wire = GPodderEpisodeAction(
            podcast: addresses.podcast, episode: addresses.episode, guid: episode.guid,
            action: kind, timestamp: Int(date.timeIntervalSince1970), device: account.deviceID
        )
        let marker = StoredSyncMarkerRecord(
            markerKey: UUID().uuidString, generation: generation, domainRaw: domain,
            entityID: entity, modifiedAt: date
        )
        marker.kindRaw = kind
        marker.passID = episode.listenPassID
        marker.localRevision = episode.localRevision
        marker.payloadData = try JSONEncoder().encode(SyncOutboxEvent(
            version: 1, subscribedURL: nil, isSubscribed: nil, action: wire
        ))
        context.insert(marker)
    }

    private func promoteCompletionIntent(for episode: StoredEpisodeRecord) throws {
        var blocked: [String: [StoredSyncMarkerRecord]]?
        try promoteCompletionIntent(for: episode, blocked: &blocked)
    }

    /// `blocked` caches the completions waiting for a duration, loaded the first time a played episode needs
    /// them, so a refresh of a mostly played feed reads that table once rather than once per episode.
    private func promoteCompletionIntent(
        for episode: StoredEpisodeRecord, blocked: inout [String: [StoredSyncMarkerRecord]]?
    ) throws {
        guard episode.playedState == true,
              let duration = episode.observedDuration ?? episode.duration,
              duration.isFinite && duration > 0 else { return }
        if blocked == nil {
            let completion = "completion", reason = "durationUnavailable"
            blocked = Dictionary(grouping: try fetch(FetchDescriptor<StoredSyncMarkerRecord>(predicate: #Predicate {
                $0.kindRaw == completion && $0.blockedReason == reason && $0.batchID == nil
            }), in: context), by: \.entityID)
        }
        let markers = (blocked?[episode.stableID] ?? []).filter { $0.passID == episode.listenPassID }
        guard !markers.isEmpty,
              let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
              let generation = UUID(uuidString: account.generation) else { return }
        blocked?[episode.stableID]?.removeAll { marker in markers.contains { $0 === marker } }
        for marker in markers {
            guard let data = marker.payloadData,
                  let old = try JSONDecoder().decode(SyncOutboxEvent.self, from: data).action
            else { throw LibraryStoreError.saveFailed }
            let total = Self.wholeSeconds(duration)
            let complete = GPodderEpisodeAction(
                podcast: old.podcast, episode: old.episode, guid: old.guid,
                action: "play", timestamp: old.timestamp, position: total, started: 0, total: total,
                device: old.device
            )
            episode.localRevision += 1
            let replacement = StoredSyncMarkerRecord(
                markerKey: UUID().uuidString, generation: generation,
                domainRaw: GPodderSyncDomain.playback.rawValue,
                entityID: episode.stableID, modifiedAt: marker.modifiedAt
            )
            replacement.kindRaw = "completion"
            replacement.passID = marker.passID
            replacement.localRevision = episode.localRevision
            replacement.payloadData = try JSONEncoder().encode(SyncOutboxEvent(
                version: 1, subscribedURL: nil, isSubscribed: nil, action: complete
            ))
            context.insert(replacement)
            context.delete(marker)
        }
    }

    @discardableResult
    private func upsertSyncMarker(
        domain: GPodderSyncDomain, entityID: String,
        modifiedAt: Date = .now, advancing: Bool = true
    ) throws -> Bool {
        if domain == .subscriptions {
            guard let podcast = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
                .first(where: { $0.feedID == entityID }) else { return false }
            if advancing {
                podcast.localSubscriptionRevision += 1
                podcast.localSubscriptionChangedAt = modifiedAt
            }
        }
        guard let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
              let generation = UUID(uuidString: account.generation) else { return false }
        if domain == .playback {
            guard let episode = try episodeRecord(stableID: entityID) else { return false }
            try enqueueListeningIntent(episode, kind: "checkpoint", at: modifiedAt)
            return true
        }
        guard let podcast = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .first(where: { $0.feedID == entityID }) else { return false }
        for marker in try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
        where marker.generation == account.generation && marker.domainRaw == domain.rawValue
            && marker.entityID == entityID && marker.batchID == nil {
            context.delete(marker)
        }
        // Nothing is queued under an address the server can't use; only the removal of one it lists goes out.
        if !Self.hasServerAddress(podcast) {
            let listed = try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context)
                .contains { $0.generation == account.generation && $0.feedID == entityID && $0.serverSubscribed == true }
            if podcast.isSubscribed {
                // Recorded as not on the server, so a full pull without it doesn't unfollow it.
                try setServerSubscription(entityID, membership: false, generation: generation)
                return false
            }
            if !listed { return false }
        }
        let marker = StoredSyncMarkerRecord(
            markerKey: UUID().uuidString, generation: generation,
            domainRaw: domain.rawValue, entityID: entityID, modifiedAt: modifiedAt
        )
        marker.kindRaw = "subscription"
        marker.localRevision = podcast.localSubscriptionRevision
        marker.payloadData = try JSONEncoder().encode(SyncOutboxEvent(
            version: 1, subscribedURL: podcast.effectiveURL,
            isSubscribed: podcast.isSubscribed, action: nil
        ))
        context.insert(marker)
        return true
    }


    private func deleteAccountScopedSyncRows() throws {
        for row in try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context) { context.delete(row) }
        for row in try fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>(), in: context) { context.delete(row) }
        for row in try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>(), in: context) { context.delete(row) }
        for row in try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>(), in: context) {
            context.delete(row)
        }
        for row in try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context) {
            context.delete(row)
        }
        for row in try fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>(), in: context) { context.delete(row) }
    }

    private func rollbackChanges() {
        context.rollback()
    }


    private static func wholeSeconds(_ value: TimeInterval) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= TimeInterval(Int.max) ? Int.max : Int(value)
    }

    private func saveAndPublish(publishSnapshot: Bool = true, publishLibraryList: Bool = false) throws {
        pendingSave = true
        pendingSnapshot = pendingSnapshot || publishSnapshot || publishLibraryList
        pendingLibraryList = pendingLibraryList || publishLibraryList
    }

    static func episodeIDString(_ episodeID: EpisodeID) -> String {
        "\(episodeID.feedID.rawValue.count):\(episodeID.feedID.rawValue)\(episodeID.guid)"
    }

    private static func episodeID(_ record: StoredEpisodeRecord) -> EpisodeID {
        EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid)
    }

    private static func isRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    /// Whether only the proxy has the show, so its original address is a web page: its feed names the source.
    private static func isProxyOnly(_ record: StoredPodcastRecord) -> Bool { record.provider != nil }

    /// A show only the proxy has can be fetched at a proxied address alone.
    private static func hasFeedAddress(_ record: StoredPodcastRecord) -> Bool {
        !isProxyOnly(record) || URL(string: record.effectiveURL).flatMap(ProxiedFeedURL.original(of:)) != nil
    }

    /// Whether a sync server could use the podcast's address: a proxied one, or a publisher's feed.
    private static func hasServerAddress(_ record: StoredPodcastRecord) -> Bool {
        guard let url = URL(string: record.effectiveURL) else { return false }
        return ProxiedFeedURL.original(of: url) != nil
            || (!isProxyOnly(record) && ProxiedFeedURL.portable(url) != nil)
    }

    private static func storedPodcast(_ record: StoredPodcastRecord, followDatesSince: Date?) -> StoredPodcast {
        let followedAt = record.localSubscriptionChangedAt.flatMap { date in
            record.isSubscribed && followDatesSince.map { date >= $0 } == true ? date : nil
        }
        return StoredPodcast(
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
            copyright: record.copyright,
            podcastGUID: record.podcastGUID
                ?? URL(string: record.effectiveURL).map(PodcastGUID.derived(from:)) ?? record.feedID,
            followedAt: followedAt,
            provider: record.provider
        )
    }


    /// Each snapshot episode's stored key, in snapshot order, and its feed order.
    private struct EpisodeIndex {
        let keys: [String]
        let sourceOrder: [String: Int]
        let position: [String: Int]

        init(keys: [String], sourceOrder: [String: Int]) {
            self.keys = keys
            self.sourceOrder = sourceOrder
            position = Dictionary(keys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private func makeSnapshot(
        _ context: ModelContext, episodeRecords: [StoredEpisodeRecord]
    ) throws -> (LibrarySnapshot, EpisodeIndex) {
        #if DEBUG
        work.snapshotRebuilds += 1
        #endif
        let allPodcastRecords = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
        let playback = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first
        let (podcasts, feedSchedules) = Self.podcastSlices(
            allPodcastRecords.filter(\.isSubscribed), followDatesSince: followDatesSince)
        let unfollowedPodcasts = Self.unfollowedPodcasts(allPodcastRecords, followDatesSince: followDatesSince)

        let sortedRecords = Self.sortedEpisodeRecords(episodeRecords)
        let episodes = sortedRecords.map(Self.storedEpisode)
        let index = EpisodeIndex(
            keys: sortedRecords.map(\.stableID),
            sourceOrder: Dictionary(sortedRecords.map { ($0.stableID, $0.sourceOrder) },
                                    uniquingKeysWith: { first, _ in first })
        )
        let episodeIDs = Dictionary(uniqueKeysWithValues: episodeRecords.map {
            ($0.stableID, EpisodeID(feedID: FeedID(rawValue: $0.feedID), guid: $0.guid))
        })
        let queue = episodeRecords
            .compactMap { record in record.queuePosition.map { ($0, record.stableID) } }
            .sorted { $0.0 < $1.0 }
            .compactMap { episodeIDs[$0.1] }
        let downloads = LibrarySnapshot.downloadMetadata(from: episodes)

        return (LibrarySnapshot(
            podcasts: podcasts,
            unfollowedPodcasts: unfollowedPodcasts,
            feedSchedules: feedSchedules,
            episodes: episodes,
            downloads: downloads,
            session: PlaybackSessionState(
                current: playback?.currentEpisodeKey.flatMap { episodeIDs[$0] },
                position: playback?.position ?? 0,
                queue: queue,
                rate: playback.map { $0.rate.isFinite && $0.rate > 0 ? $0.rate : 1 } ?? 1,
                sleepDeadline: playback?.sleepDeadline,
                sleepEndEpisode: playback?.sleepEndEpisodeKey.flatMap { episodeIDs[$0] },
                sessionRevision: playback?.sessionRevision ?? 0,
                didReachEnd: playback?.didReachEnd ?? false,
                pausedAt: playback?.pausedAt
            )
        ), index)
    }

    /// Rebuilds only what the transaction touched: edited episodes in place, the episodes of any feed that
    /// gained, lost or reordered episodes, the podcasts if any changed, and the small session. Episodes are
    /// sorted by feed, so each feed is one run of the list and can be replaced on its own.
    private func patchedSnapshot() throws -> LibrarySnapshot? {
        var rebuiltFeeds = unpublishedFeeds
        var podcastsChanged = unpublishedPodcasts
        for model in context.insertedModelsArray + context.deletedModelsArray {
            if let record = model as? StoredEpisodeRecord { rebuiltFeeds.insert(record.feedID) }
            if model is StoredPodcastRecord { podcastsChanged = true }
        }
        var edited: [StoredEpisodeRecord] = []
        for model in context.changedModelsArray {
            if model is StoredPodcastRecord { podcastsChanged = true }
            guard let record = model as? StoredEpisodeRecord else { continue }
            if episodeIndex.position[record.stableID] == nil
                || episodeIndex.sourceOrder[record.stableID] != record.sourceOrder {
                rebuiltFeeds.insert(record.feedID)
            } else {
                edited.append(record)
            }
        }
        var episodes = snapshot.episodes
        var downloads = snapshot.downloads
        var index = episodeIndex
        if !rebuiltFeeds.isEmpty {
            // Unchanged feeds keep their episodes and stored keys; rebuilt feeds take theirs from the records.
            var runs: [(feedID: String, episodes: ArraySlice<StoredEpisode>, keys: ArraySlice<String>)] = []
            var start = episodes.startIndex
            while start < episodes.endIndex {
                let feedID = episodes[start].id.feedID.rawValue
                let end = episodes[start...].firstIndex { $0.id.feedID.rawValue != feedID } ?? episodes.endIndex
                if !rebuiltFeeds.contains(feedID) { runs.append((feedID, episodes[start..<end], index.keys[start..<end])) }
                start = end
            }
            var sourceOrder = index.sourceOrder
            for feedID in rebuiltFeeds {
                let records = Self.sortedEpisodeRecords(try fetch(FetchDescriptor<StoredEpisodeRecord>(
                    predicate: #Predicate { $0.feedID == feedID }
                ), in: context))
                for record in records { sourceOrder[record.stableID] = record.sourceOrder }
                runs.append((feedID, ArraySlice(records.map(Self.storedEpisode)), ArraySlice(records.map(\.stableID))))
            }
            runs.sort { $0.feedID < $1.feedID }
            episodes = runs.flatMap(\.episodes)
            let keys = runs.flatMap(\.keys)
            let present = Set(keys)
            index = EpisodeIndex(keys: keys, sourceOrder: sourceOrder.filter { present.contains($0.key) })
            downloads = LibrarySnapshot.downloadMetadata(from: episodes)
        }
        var editedPositions: [Int] = []
        for record in edited {
            guard let position = index.position[record.stableID] else { continue }
            let episode = Self.storedEpisode(record)
            episodes[position] = episode
            downloads[episode.id] = episode.download
            editedPositions.append(position)
        }
        pendingEpisodeIndex = index
        // Positions only hold when no feed was rebuilt; otherwise the diff compares the whole list.
        pendingEditedPositions = rebuiltFeeds.isEmpty ? editedPositions : nil
        let podcastRecords = podcastsChanged ? try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context) : nil
        let followDatesSince = self.followDatesSince
        let (podcasts, feedSchedules) = podcastRecords.map {
            Self.podcastSlices($0.filter(\.isSubscribed), followDatesSince: followDatesSince)
        } ?? (snapshot.podcasts, snapshot.feedSchedules)
        let unfollowedPodcasts = podcastRecords.map { Self.unfollowedPodcasts($0, followDatesSince: followDatesSince) }
            ?? snapshot.unfollowedPodcasts
        let playback = try fetch(FetchDescriptor<StoredPlaybackRecord>(), in: context).first
        let queue = try fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.queuePosition != nil }
        ), in: context)
            .compactMap { record in record.queuePosition.map { ($0, Self.episodeID(record)) } }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        let episodeID = { (key: String?) in key.flatMap { index.position[$0] }.map { episodes[$0].id } }
        let session = PlaybackSessionState(
            current: episodeID(playback?.currentEpisodeKey),
            position: playback?.position ?? 0,
            queue: queue,
            rate: playback.map { $0.rate.isFinite && $0.rate > 0 ? $0.rate : 1 } ?? 1,
            sleepDeadline: playback?.sleepDeadline,
            sleepEndEpisode: episodeID(playback?.sleepEndEpisodeKey),
            sessionRevision: playback?.sessionRevision ?? 0,
            didReachEnd: playback?.didReachEnd ?? false,
            pausedAt: playback?.pausedAt
        )
        // A feed's summary depends on its episodes, whether it is followed and which of its episodes are
        // current or queued; only feeds where one of those moved are recomputed.
        var changedFeeds = Set(rebuiltFeeds.map(FeedID.init(rawValue:)))
        changedFeeds.formUnion(edited.map { FeedID(rawValue: $0.feedID) })
        changedFeeds.formUnion(snapshot.session.scheduledEpisodeIDs
            .symmetricDifference(session.scheduledEpisodeIDs).map(\.feedID))
        return LibrarySnapshot(
            podcasts: podcasts,
            unfollowedPodcasts: unfollowedPodcasts,
            feedSchedules: feedSchedules,
            episodes: episodes,
            downloads: downloads,
            session: session,
            previousRecent: snapshot.recent,
            changedFeeds: podcastsChanged ? nil : changedFeeds
        )
    }

    /// The feeds and podcasts a non-publishing write touched, kept for the next publishing write.
    private func touchedRecords() -> (feeds: Set<String>, podcasts: Bool) {
        var feeds: Set<String> = []
        var podcasts = false
        for model in context.insertedModelsArray + context.changedModelsArray + context.deletedModelsArray {
            if let record = model as? StoredEpisodeRecord { feeds.insert(record.feedID) }
            if model is StoredPodcastRecord { podcasts = true }
        }
        return (feeds, podcasts)
    }

    private static func podcastSlices(
        _ records: [StoredPodcastRecord], followDatesSince: Date?
    ) -> ([StoredPodcast], [FeedID: FeedSchedule]) {
        let podcasts = records
            .sorted { ($0.followedOrder, $0.feedID) < ($1.followedOrder, $1.feedID) }
            .map { storedPodcast($0, followDatesSince: followDatesSince) }
        let schedules = Dictionary(records.map {
            (FeedID(rawValue: $0.feedID),
             FeedSchedule(lastCheckedAt: $0.lastFeedCheckedAt, nextAttemptAt: $0.nextFeedAttemptAt))
        }, uniquingKeysWith: { first, _ in first })
        return (podcasts, schedules)
    }

    /// Podcasts stored but not followed (unfollowed, or only previewed), so their episodes still show the
    /// podcast's title and artwork when they play.
    private static func unfollowedPodcasts(
        _ records: [StoredPodcastRecord], followDatesSince: Date?
    ) -> [FeedID: StoredPodcast] {
        Dictionary(records.filter { !$0.isSubscribed }.map {
            (FeedID(rawValue: $0.feedID), storedPodcast($0, followDatesSince: followDatesSince))
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func sortedEpisodeRecords(_ records: [StoredEpisodeRecord]) -> [StoredEpisodeRecord] {
        // Read each record's keys once: a SwiftData property read is slow, and the comparator runs n log n times.
        records.map { (key: ($0.feedID, $0.sourceOrder, $0.guid), record: $0) }
            .sorted { $0.key < $1.key }
            .map(\.record)
    }

    private static func storedEpisodes(from records: [StoredEpisodeRecord]) -> [StoredEpisode] {
        sortedEpisodeRecords(records).map(storedEpisode)
    }

    private static func storedEpisode(_ record: StoredEpisodeRecord) -> StoredEpisode {
        let download = record.downloadRelativePath.flatMap { path in
            record.downloadByteCount.map { DownloadMetadata(relativePath: path, byteCount: $0) }
        }
        return StoredEpisode(
            id: EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid),
            title: record.title,
            author: record.author,
            enclosureURL: URL(string: record.enclosureURL)!,
            publicationDate: record.publicationDate,
            // Checked on reading too: an impossible one stored by an earlier version would crash every launch.
            duration: [record.observedDuration, record.duration].lazy.compactMap { $0 }
                .first(where: ProgressRules.hasKnownDuration),
            artworkURL: record.artworkURL.flatMap(URL.init(string:)),
            progress: record.progress,
            listening: listeningState(record),
            controlRevision: record.controlRevision,
            lastListenedAt: record.lastListenedAt,
            download: download,
            chaptersData: record.chaptersData,
            transcriptsData: record.transcriptsData,
            language: record.language,
            generatedChaptersData: record.generatedChaptersData,
            generatedChaptersOrigin: record.generatedChaptersOrigin.flatMap(ChapterOrigin.init(rawValue:)),
            episodeType: record.episodeTypeRaw.flatMap(EpisodeType.init(rawValue:)),
            segmentsURL: record.segmentsURL.flatMap(URL.init(string:)),
            chaptersURL: record.chaptersURL.flatMap(URL.init(string:)),
            fileTimelineSize: record.fileTimelineSize
        )
    }
    private static let fallbackPassNamespace = UUID(uuidString: "8d1c6f3e-5b2a-4c7e-9f10-3a6b2d4e5f71")!

    private static func fallbackPassID(_ stableID: String) -> UUID {
        PodcastGUID.uuidV5(namespace: fallbackPassNamespace, name: stableID)
    }

    private static func listeningState(_ record: StoredEpisodeRecord) -> ListeningState {
        ListeningState(
            // Without a stored pass, the fallback is derived from the episode, so rebuilding the snapshot doesn't
            // make an unchanged episode look changed.
            passID: UUID(uuidString: record.listenPassID ?? "") ?? fallbackPassID(record.stableID),
            passStartedAt: record.listenPassStartedAt,
            position: record.progress,
            furthestPosition: record.furthestProgress,
            isPlayed: record.playedState ?? false,
            completedAt: record.completedAt,
            updatedAt: record.listeningUpdatedAt,
            lastLocalSeekAt: record.lastLocalSeekAt,
            lastLocalExplicitAt: record.lastLocalExplicitAt
        )
    }

    #if DEBUG
    /// UI-test fixtures only: finishes every episode of a feed in one save, the way a big sync leaves them.
    func fixtureFinishAllEpisodes(of feedID: FeedID, at date: Date) throws {
        let key = feedID.rawValue
        let records = try fetch(FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { $0.feedID == key }), in: context)
        for record in records {
            let duration = record.duration ?? 0
            Self.updateListening(record, state: ListeningState(
                passID: UUID(), position: duration, furthestPosition: duration, isPlayed: true,
                completedAt: date, updatedAt: date
            ))
        }
        try saveAndPublish(publishLibraryList: true)
    }
    #endif

    private static func updateListening(_ record: StoredEpisodeRecord, state: ListeningState) {
        record.listenPassID = state.passID.uuidString
        record.listenPassStartedAt = state.passStartedAt
        record.progress = state.position
        record.furthestProgress = state.furthestPosition
        record.playedState = state.isPlayed
        record.completedAt = state.completedAt
        record.listeningUpdatedAt = state.updatedAt
        record.lastLocalSeekAt = state.lastLocalSeekAt
        record.lastLocalExplicitAt = state.lastLocalExplicitAt
    }
    func setCredentialKey(_ pointer: String, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        account.credentialKey = pointer
        try saveAndPublish(publishSnapshot: false)
    }

    func updateSyncAccountCapabilities(
        serverKindRaw: String, actionCursorSupported: Bool?, expectedGeneration: UUID
    ) throws {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        account.serverKindRaw = serverKindRaw
        account.actionCursorSupported = actionCursorSupported
        try saveAndPublish(publishSnapshot: false)
    }
    func advanceExchangeDomain(expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        account.nextExchangeDomainRaw = account.nextExchangeDomainRaw == "subscriptions"
            ? "playback" : "subscriptions"
        try saveAndPublish(publishSnapshot: false)
    }
    func finishFullRepair(at date: Date, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        account.needsFullRepair = false
        account.lastFullActionPull = date
        try saveAndPublish(publishSnapshot: false)
    }
    private func setServerSubscription(_ feedID: String, membership: Bool, generation: UUID) throws {
        let identifier = generation.uuidString + "|" + feedID
        let rows = try fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>(), in: context)
        let row = rows.first { $0.feedID == feedID && $0.generation == generation.uuidString }
            ?? SchemaV6.StoredSyncSubscriptionRecord()
        if row.generation.isEmpty {
            row[keyPath: \.key] = identifier
            row.feedID = feedID
            row.generation = generation.uuidString
            context.insert(row)
        }
        row.serverSubscribed = membership
    }
    func syncDomainStatuses() throws -> [SyncDomainStatus] {
        let generation = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first?.generation
        let domains = try fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>(), in: context)
        let markers = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
        return [GPodderSyncDomain.subscriptions, .playback].map { domain in
            let row = domains.first { $0.generation == generation && $0.domainRaw == domain.rawValue }
            let rows = markers.filter { $0.generation == generation && $0.domainRaw == domain.rawValue }
            return SyncDomainStatus(
                domain: domain, lastSuccessfulAt: row?.lastSuccessfulAt,
                failureCount: row?.failureCount ?? 0, retryAt: row?.retryAt,
                errorCode: row?.errorCode, errorMessage: row?.errorMessage,
                pendingCount: rows.count, blockedCount: rows.filter { $0.blockedReason != nil }.count
            )
        }
    }
    func recordSyncDomainResult(
        domain: GPodderSyncDomain, at date: Date, errorCode: String?,
        errorMessage: String?, retryAt: Date?, expectedGeneration: UUID
    ) throws {
        try requireGeneration(expectedGeneration)
        let identifier = expectedGeneration.uuidString + "|" + domain.rawValue
        let rows = try fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>(), in: context)
        let row = rows.first { $0.generation == expectedGeneration.uuidString
            && $0.domainRaw == domain.rawValue } ?? SchemaV6.StoredSyncDomainRecord()
        if row.generation.isEmpty {
            row[keyPath: \.key] = identifier
            row.generation = expectedGeneration.uuidString
            row.domainRaw = domain.rawValue
            context.insert(row)
        }
        if errorCode == nil {
            row.lastSuccessfulAt = date
            row.failureCount = 0
        } else {
            row.failureCount += 1
        }
        row.errorCode = errorCode
        row.errorMessage = errorMessage
        row.retryAt = retryAt
        let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first!
        let dates = [GPodderSyncDomain.subscriptions, .playback].compactMap { current in
            if current == domain { return row.lastSuccessfulAt }
            return rows.first { $0.domainRaw == current.rawValue
                && $0.generation == account.generation }?.lastSuccessfulAt
        }
        account.lastSuccessfulSync = dates.count == 2 ? dates.min() : nil
        try saveAndPublish(publishSnapshot: false)
    }
    func syncBatches(expectedGeneration: UUID) throws -> [SyncCapturedBatch] {
        try requireGeneration(expectedGeneration)
        return try fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>(), in: context)
            .filter { $0.generation == expectedGeneration.uuidString }
            .sorted { $0.capturedAt < $1.capturedAt }
            .compactMap(Self.batchSnapshot)
    }

    private static func batchSnapshot(_ row: SchemaV6.StoredSyncBatchRecord) -> SyncCapturedBatch? {
        guard let id = UUID(uuidString: row[keyPath: \.key]),
              let domain = GPodderSyncDomain(rawValue: row.domainRaw),
              let state = SyncBatchState(rawValue: row.stateRaw) else { return nil }
        return SyncCapturedBatch(id: id, domain: domain, body: row.body, state: state)
    }

    private struct CapturedEventID: Codable {
        let id: String
        let revision: Int64
    }
    func captureSyncBatch(
        domain: GPodderSyncDomain, limit: Int, expectedGeneration: UUID
    ) throws -> SyncCapturedBatch? {
        try requireGeneration(expectedGeneration)
        let rows = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
            .filter { $0.generation == expectedGeneration.uuidString && $0.domainRaw == domain.rawValue }
            .sorted { ($0.entityID, $0.modifiedAt, $0.markerIdentifier)
                < ($1.entityID, $1.modifiedAt, $1.markerIdentifier) }
        let claimed = Set(rows.filter { $0.batchID != nil }.map(\.entityID))
        let deferred = Set<String>(try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>(), in: context)
            .filter { $0.generation == expectedGeneration.uuidString
                && $0.waitingReason == "activePlaybackBoundary" }
            .compactMap { action in
                try? JSONDecoder().decode(GPodderEpisodeAction.self, from: action.encodedAction)
            }
            .compactMap { action -> String? in
                guard let url = URL(string: action.podcast),
                      let podcast = try? podcastRecord(matching: url) else { return nil }
                return action.guid.map {
                    Self.episodeIDString(EpisodeID(feedID: FeedID(rawValue: podcast.feedID), guid: $0))
                }
            })
        var selected = Array(rows.filter { $0.batchID == nil && !claimed.contains($0.entityID)
            && !deferred.contains($0.entityID) && !$0.evidenceUploaded
            && ($0.blockedReason == nil || $0.blockedReason == "durationUnavailable") }
            .prefix(max(0, min(100, limit))))
        guard !selected.isEmpty else { return nil }
        let events = try selected.map { row -> SyncOutboxEvent in
            guard let data = row.payloadData else { throw LibraryStoreError.saveFailed }
            return try JSONDecoder().decode(SyncOutboxEvent.self, from: data)
        }
        let body: Data
        switch domain {
        case .subscriptions:
            let additions = events.compactMap { $0.isSubscribed == true ? $0.subscribedURL : nil }
            let removals = events.compactMap { $0.isSubscribed == false ? $0.subscribedURL : nil }
            body = try JSONSerialization.data(withJSONObject: ["add": additions, "remove": removals],
                                              options: [.sortedKeys])
        case .playback:
            let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first
            let kind = account?.serverKindRaw
            var actions: [GPodderEpisodeAction] = []
            let fileEntities = Array(Set(selected.filter { $0.kindRaw == "download" || $0.kindRaw == "delete" }
                .map(\.entityID)))
            var episodes: [String: StoredEpisodeRecord] = [:]
            var podcasts: [String: StoredPodcastRecord] = [:]
            if !fileEntities.isEmpty {
                episodes = Dictionary(
                    try fetch(FetchDescriptor<StoredEpisodeRecord>(
                        predicate: #Predicate { fileEntities.contains($0.stableID) }
                    ), in: context).map { ($0.stableID, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                let feedIDs = Array(Set(episodes.values.map(\.feedID)))
                podcasts = Dictionary(
                    try fetch(FetchDescriptor<StoredPodcastRecord>(
                        predicate: #Predicate { feedIDs.contains($0.feedID) }
                    ), in: context).map { ($0.feedID, $0) },
                    uniquingKeysWith: { first, _ in first }
                )
            }
            let deviceID = account?.deviceID
            let budget = max(0, min(100, limit))
            var included = 0
            for (index, row) in selected.enumerated() {
                guard var action = events[index].action else { throw LibraryStoreError.saveFailed }
                if kind == GPodderServerKind.nextcloud.rawValue && action.action == "new" {
                    action = GPodderEpisodeAction(
                        podcast: action.podcast, episode: action.episode, guid: action.guid,
                        action: "play", timestamp: action.timestamp, position: 0,
                        started: action.total.map { _ in 0 }, total: action.total, device: action.device
                    )
                }
                var rowActions = [action]
                if row.kindRaw == "download" || row.kindRaw == "delete" {
                    // goPodder keeps one row per episode (last write wins), so a bare download/delete
                    // would make the server forget the episode's position and played state. Re-assert
                    // the current listening state right after it. It keeps the state's own time: a
                    // newer stamp would let clients like AntennaPod take stale progress as newer.
                    if let episode = episodes[row.entityID],
                       episode.playedState == true || episode.furthestProgress > 0,
                       let podcast = podcasts[episode.feedID], let deviceID,
                       let addresses = Self.outgoingAddresses(podcast, episode),
                       let stamp = episode.listeningUpdatedAt.map({ Int($0.timeIntervalSince1970) })
                        ?? (episode.lastLocalWireTimestamp > 0 ? episode.lastLocalWireTimestamp : nil) {
                        let duration = episode.observedDuration ?? episode.duration
                        let total = duration.flatMap { $0.isFinite && $0 > 0 ? Self.wholeSeconds($0) : nil }
                        let position = episode.playedState == true
                            ? total : Self.wholeSeconds(episode.furthestProgress)
                        rowActions.append(GPodderEpisodeAction(
                            podcast: addresses.podcast, episode: addresses.episode, guid: episode.guid,
                            action: "play", timestamp: stamp,
                            position: position, started: total.map { _ in 0 }, total: total,
                            device: deviceID
                        ))
                    }
                }
                // The server rejects more than 100 actions per POST; re-asserted plays count.
                if included > 0 && actions.count + rowActions.count > budget { break }
                actions.append(contentsOf: rowActions)
                included += 1
            }
            selected = Array(selected.prefix(included))
            body = try JSONEncoder().encode(actions)
        }
        let id = UUID()
        let batch = SchemaV6.StoredSyncBatchRecord()
        batch[keyPath: \.key] = id.uuidString
        batch.generation = expectedGeneration.uuidString
        batch.domainRaw = domain.rawValue
        batch.capturedAt = .now
        batch.body = body
        batch.eventIDsAndRevisions = try JSONEncoder().encode(
            selected.map { CapturedEventID(id: $0.markerIdentifier, revision: $0.localRevision) }
        )
        context.insert(batch)
        for row in selected { row.batchID = id.uuidString }
        try saveAndPublish(publishSnapshot: false)
        return Self.batchSnapshot(batch)
    }
    func markSyncBatchUncertain(batchID: UUID, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        guard let batch = try syncBatchRecord(batchID) else { return }
        batch.stateRaw = SyncBatchState.uncertain.rawValue
        try saveAndPublish(publishSnapshot: false)
    }

    func releaseSyncBatch(batchID: UUID, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        guard let batch = try syncBatchRecord(batchID) else { return }
        for row in try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
        where row.batchID == batchID.uuidString && row.generation == expectedGeneration.uuidString {
            row.batchID = nil
        }
        context.delete(batch)
        try saveAndPublish(publishSnapshot: false)
    }

    private func syncBatchRecord(_ id: UUID) throws -> SchemaV6.StoredSyncBatchRecord? {
        try fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>(), in: context)
            .first { $0[keyPath: \.key] == id.uuidString }
    }

    func reconcileSyncBatch(batchID: UUID, expectedGeneration: UUID) throws -> SyncCapturedBatch? {
        try requireGeneration(expectedGeneration)
        guard let batch = try syncBatchRecord(batchID) else { return nil }
        let claimed = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
            .filter { $0.batchID == batchID.uuidString }
        let rows = try JSONDecoder().decode([CapturedEventID].self, from: batch.eventIDsAndRevisions)
        guard claimed.count == rows.count && claimed.allSatisfy({ row in
            rows.contains { $0.id == row.markerIdentifier && $0.revision == row.localRevision }
        }) else {
            for row in claimed { row.batchID = nil }
            context.delete(batch)
            try saveAndPublish(publishSnapshot: false)
            return nil
        }
        let claimedEntities = claimed.map(\.entityID)
        let episodes = Dictionary(
            try fetch(
                FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { claimedEntities.contains($0.stableID) }),
                in: context
            ).map { ($0.stableID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let deferredEntities = Set<String>(try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>(), in: context)
            .filter { $0.generation == expectedGeneration.uuidString
                && $0.waitingReason == "activePlaybackBoundary" }
            .compactMap { action in
                try? JSONDecoder().decode(GPodderEpisodeAction.self, from: action.encodedAction)
            }
            .compactMap { action -> String? in
                guard let url = URL(string: action.podcast),
                      let podcast = try? podcastRecord(matching: url),
                      let guid = action.guid else { return nil }
                return Self.episodeIDString(EpisodeID(feedID: FeedID(rawValue: podcast.feedID), guid: guid))
            })
        if claimed.contains(where: { deferredEntities.contains($0.entityID) }) { return nil }
        let heads = try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>(), in: context)
        var mustRecapture = false
        var retired = Set<String>()
        for row in claimed {
            guard row.domainRaw == GPodderSyncDomain.playback.rawValue,
                  row.kindRaw != "download", row.kindRaw != "delete",
                  let episode = episodes[row.entityID],
                  let data = row.payloadData,
                  let action = try JSONDecoder().decode(SyncOutboxEvent.self, from: data).action
            else { continue }
            let head = heads.first { $0.generation == expectedGeneration.uuidString
                && $0.episodeID == row.entityID }
            if row.passID != episode.listenPassID
                || row.kindRaw == "checkpoint" && (head?.eventTime ?? .distantPast) > row.modifiedAt
                    && episode.furthestProgress > TimeInterval(action.position ?? 0) {
                retired.insert(row.markerIdentifier)
                context.delete(row)
                mustRecapture = true
            }
        }
        if mustRecapture {
            for row in claimed where !retired.contains(row.markerIdentifier) { row.batchID = nil }
            context.delete(batch)
            try saveAndPublish(publishSnapshot: false)
            return nil
        }
        return Self.batchSnapshot(batch)
    }

    func acknowledgeSyncBatch(
        batchID: UUID, rewrites: [String: String], expectedGeneration: UUID
    ) throws {
        try requireGeneration(expectedGeneration)
        guard let batch = try syncBatchRecord(batchID) else { throw LibraryStoreError.saveFailed }
        let claimed = try fetch(FetchDescriptor<StoredSyncMarkerRecord>(), in: context)
            .filter { $0.batchID == batchID.uuidString && $0.generation == expectedGeneration.uuidString }
        let captured = try JSONDecoder().decode([CapturedEventID].self, from: batch.eventIDsAndRevisions)
        guard captured.count == claimed.count && claimed.allSatisfy({ row in
            captured.contains { $0.id == row.markerIdentifier && $0.revision == row.localRevision }
        }) else { throw LibraryStoreError.saveFailed }
        var changedURL = false
        for row in claimed {
            guard let data = row.payloadData else { throw LibraryStoreError.saveFailed }
            let event = try JSONDecoder().decode(SyncOutboxEvent.self, from: data)
            let originalURL = event.subscribedURL ?? event.action?.episode
            if let originalURL, let rewritten = rewrites[originalURL] {
                guard let normalized = FeedURLNormalizer.normalize(URL(string: rewritten) ?? URL(fileURLWithPath: "/"))
                else {
                    row.batchID = nil
                    row.blockedReason = "rejectedURL"
                    continue
                }
                let kind = event.subscribedURL == nil ? "episode" : "feed"
                let feedID = kind == "episode"
                    ? try episodeRecord(stableID: row.entityID)?.feedID : nil
                let identifier = [kind, feedID ?? "", normalized.absoluteString].joined(separator: "|")
                let aliases = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(), in: context)
                if aliases.contains(where: { $0.stableID == identifier && $0.targetID != row.entityID }) {
                    row.batchID = nil
                    row.blockedReason = "identityConflict"
                    continue
                }
                if !aliases.contains(where: { $0.stableID == identifier }) {
                    let alias = SchemaV6.StoredURLAliasRecord()
                    alias.stableID = identifier
                    alias.kindRaw = kind
                    alias.normalizedURL = normalized.absoluteString
                    alias.feedID = feedID
                    alias.targetID = row.entityID
                    context.insert(alias)
                }
                if kind == "feed" {
                    if let podcast = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
                        .first(where: { $0.feedID == row.entityID }) {
                        try repointFeed(podcast, to: normalized)
                        changedURL = true
                    }
                } else if let episode = try episodeRecord(stableID: row.entityID) {
                    episode.enclosureURL = normalized.absoluteString
                    changedURL = true
                }
            }
            if row.blockedReason == "durationUnavailable" {
                row.evidenceUploaded = true
                row.batchID = nil
            } else if row.batchID != nil {
                if let subscribed = event.isSubscribed {
                    try setServerSubscription(row.entityID, membership: subscribed, generation: expectedGeneration)
                }
                context.delete(row)
            }
        }
        context.delete(batch)
        try saveAndPublish(publishSnapshot: changedURL, publishLibraryList: changedURL)
    }
    /// `scopedTo` limits the pass to actions for one podcast, when only that feed's episodes changed: actions
    /// waiting on other podcasts can't resolve, and checking them against the whole episode table held the
    /// library's one transaction queue for about a second per refreshed feed.
    private func applyRemoteActions(
        _ actions: [GPodderEpisodeAction], generation: UUID,
        serverTime: Date?, activeEpisodeID: EpisodeID?,
        releasingPlaybackBoundaryFor boundaryEpisodeID: EpisodeID? = nil,
        scopedTo scopeFeedID: String? = nil
    ) throws -> Bool {
        let inbox = try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>(), in: context)
        var seen = Set(inbox.map { $0[keyPath: \.key] })
        var changed = false
        for action in actions where action.action == "new" || action.action == "play" {
            let identifier = generation.uuidString + "|" + GPodderReconciler.fingerprint(for: action)
            guard seen.insert(identifier).inserted else { continue }
            let row = SchemaV6.StoredRemoteActionRecord()
            row[keyPath: \.key] = identifier
            row.generation = generation.uuidString
            row.podcastURL = FeedURLNormalizer.normalize(action.podcast)?.absoluteString ?? action.podcast
            row.enclosureURL = FeedURLNormalizer.normalize(action.episode)?.absoluteString ?? action.episode
            row.guid = action.guid
            row.device = action.device
            row.eventTime = action.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            row.responseServerTime = serverTime
            row.encodedAction = try JSONEncoder().encode(action)
            row.waitingReason = "unknownEpisode"
            context.insert(row)
        }
        let scopeURLs = try scopeFeedID.map(remotePodcastURLs(feedID:))
        let rows = try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>(), in: context)
            .filter { $0.generation == generation.uuidString && scopeURLs?.contains($0.podcastURL) != false }
            .map { row -> (row: SchemaV6.StoredRemoteActionRecord, action: GPodderEpisodeAction,
                           event: ListeningEvent) in
                let action = try JSONDecoder().decode(GPodderEpisodeAction.self, from: row.encodedAction)
                guard let event = GPodderReconciler.listeningEvent(
                    for: action, responseServerTime: row.responseServerTime
                ) else { throw LibraryStoreError.saveFailed }
                return (row, action, event)
            }
            .sorted { ListeningRules.remoteEventPrecedes($0.event, $1.event) }
        guard !rows.isEmpty else { return changed }
        let lookup = try remoteEpisodeActionLookup(feedID: scopeFeedID)
        let playback = try playbackRecord()
        var headRows = try fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>(), in: context)
        var deferredEpisodes = Set<EpisodeID>()
        for (row, action, event) in rows {
            guard let url = URL(string: row.podcastURL) else { continue }
            let podcast = lookup.podcast(matching: url.absoluteString)
            let found = podcast.flatMap { remoteEpisodeRecord(for: action, podcast: $0, lookup: lookup) }
            if scopeFeedID != nil, podcast?.feedID != scopeFeedID { continue }
            // An action naming a podcast the library doesn't know by that address still reaches its episode.
            guard let episode = found ?? (scopeFeedID == nil ? lookup.episodeAnywhere(for: action) : nil)
            else { continue }
            let episodeID = Self.episodeID(episode)
            if row.waitingReason == "activePlaybackBoundary" && boundaryEpisodeID != episodeID {
                deferredEpisodes.insert(episodeID)
                continue
            }
            if deferredEpisodes.contains(episodeID) {
                row.waitingReason = "activePlaybackBoundary"
                continue
            }
            let headID = generation.uuidString + "|" + episode.stableID
            let headRow = headRows.first { $0[keyPath: \.key] == headID }
            let head = headRow.map { row in
                RemoteListeningHead(
                    timestamp: row.eventTime, fingerprint: row.fingerprint,
                    action: (try? JSONDecoder().decode(GPodderEpisodeAction.self, from: row.encodedAction))
                        .map { $0.action == "new" ? .new : .play } ?? .other
                )
            }
            let old = Self.listeningState(episode)
            let reduced = ListeningRules.remote(old, event: event, head: head)
            if reduced.didStartPass && activeEpisodeID == episodeID {
                row.waitingReason = "activePlaybackBoundary"
                deferredEpisodes.insert(episodeID)
                continue
            }
            if reduced.didApply {
                Self.updateListening(episode, state: reduced.state)
                if reduced.didStartPass {
                    episode.controlRevision += 1
                    if playback.currentEpisodeKey == episode.stableID {
                        playback.sessionRevision += 1
                        playback.position = reduced.state.position
                        playback.didReachEnd = false
                    }
                }
                if episode.observedDuration == nil && episode.duration == nil,
                   let total = event.total { episode.duration = total }
                listeningChanges.append(EpisodeListeningChange(
                    episodeID: episodeID, origin: .remote,
                    oldControlRevision: episode.controlRevision - (reduced.didStartPass ? 1 : 0),
                    newControlRevision: episode.controlRevision, oldState: old, newState: reduced.state
                ))
                changed = true
            }
            if let nextHead = reduced.head, nextHead != head {
                let record = headRow ?? SchemaV6.StoredRemoteActionHeadRecord()
                if headRow == nil {
                    record[keyPath: \.key] = headID
                    record.generation = generation.uuidString
                    record.episodeID = episode.stableID
                    context.insert(record)
                    headRows.append(record)
                }
                record.eventTime = nextHead.timestamp
                record.fingerprint = nextHead.fingerprint
                record.encodedAction = row.encodedAction
            }
            context.delete(row)
        }
        return changed
    }
    func feedRefreshCandidates(
        now: Date, feedIDs: Set<FeedID>? = nil, force: Bool = false
    ) throws -> [FeedRefreshCandidate] {
        try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .filter { record in
                record.isSubscribed && Self.hasFeedAddress(record)
                    && (feedIDs == nil || feedIDs!.contains(FeedID(rawValue: record.feedID)))
                    && (record.retryAfter == nil || record.retryAfter! <= now)
                    && (force || record.nextFeedAttemptAt == nil || record.nextFeedAttemptAt! <= now)
            }
            .sorted {
                ($0.lastFeedCheckedAt ?? .distantPast, $0.feedID)
                    < ($1.lastFeedCheckedAt ?? .distantPast, $1.feedID)
            }
            .compactMap { record in
                guard let url = URL(string: record.effectiveURL) else { return nil }
                return FeedRefreshCandidate(
                    feedID: FeedID(rawValue: record.feedID), url: url,
                    validators: FeedRequestValidators(etag: record.etag, lastModified: record.lastModified),
                    isProxyOnly: Self.isProxyOnly(record)
                )
            }
    }

    func nextFeedRefreshDate(now: Date) throws -> Date? {
        try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .filter { $0.isSubscribed && Self.hasFeedAddress($0) }
            .map { max($0.nextFeedAttemptAt ?? now, $0.retryAfter ?? .distantPast) }
            .min()
    }

    func beginFeedAttempt(feedID: FeedID, at date: Date, force: Bool) throws -> Bool {
        guard let record = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .first(where: { $0.feedID == feedID.rawValue }),
              record.isSubscribed,
              record.retryAfter == nil || record.retryAfter! <= date,
              force || record.nextFeedAttemptAt == nil || record.nextFeedAttemptAt! <= date
        else { return false }
        Self.assign(\.lastFeedAttemptAt, date, to: record)
        try saveAndPublish(publishSnapshot: false)
        return true
    }

    /// Whether a podcast notifies is a user setting kept outside the library (`NotificationPreferences`); this
    /// only updates the library's notification state for the change: a fresh baseline and an early check when
    /// turned on, pending alerts suppressed when turned off.
    func notificationsChanged(_ enabled: Bool, for feedID: FeedID) throws {
        guard let podcast = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .first(where: { $0.feedID == feedID.rawValue }) else { return }
        if enabled { podcast.notificationBaselineReady = false; podcast.nextFeedAttemptAt = nil }
        else { try suppressNotifications(feedID: podcast.feedID) }
        try saveAndPublish()
    }

    /// Podcasts whose notifications were on when the choice was stored in the library, before it became a setting.
    func legacyNotificationFeeds() throws -> [FeedID] {
        try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .filter { $0.isSubscribed && $0.notificationsEnabled }
            .map { FeedID(rawValue: $0.feedID) }
    }

    private func suppressNotifications(feedID: String) throws {
        for row in try fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>(), in: context)
        where row.feedID == feedID && row.deliveryStateRaw == "pending" {
            row.deliveryStateRaw = "suppressed"
        }
    }
    @discardableResult
    func commitFeedRefresh(
        feedID: FeedID, outcome: FeedRefreshCommitOutcome,
        at date: Date, alertsAuthorized: Bool, notificationsEnabled: Bool
    ) throws -> FeedRefreshCommitResult {
        var result = FeedRefreshCommitResult()
        guard let record = try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context)
            .first(where: { $0.feedID == feedID.rawValue }), record.isSubscribed
        else { return result }
        switch outcome {
        case .failed(let retryAfter):
            record.feedFailureCount += 1
            let seconds = min(3600.0, 60.0 * pow(2.0, Double(min(record.feedFailureCount - 1, 6))))
            record.nextFeedAttemptAt = max(date.addingTimeInterval(seconds), retryAfter ?? .distantPast)
            record.retryAfter = retryAfter
        case .notModified(let metadata):
            let hadValidators = record.etag != nil || record.lastModified != nil
            // A 304 often omits the validators the 200 carried; keep ours so the next request stays conditional.
            updateFeedMetadata(record, metadata: FeedResponseMetadata(
                etag: metadata.etag ?? record.etag,
                lastModified: metadata.lastModified ?? record.lastModified,
                cacheExpiration: metadata.cacheExpiration,
                retryAfter: metadata.retryAfter
            ))
            if hadValidators {
                Self.assign(\.lastFeedCheckedAt, date, to: record)
                Self.assign(\.feedFailureCount, 0, to: record)
                Self.assign(\.nextFeedAttemptAt, date.addingTimeInterval(3600), to: record)
                Self.assign(\.notificationBaselineReady, true, to: record)
            } else {
                Self.assign(\.etag, nil, to: record)
                Self.assign(\.lastModified, nil, to: record)
                Self.assign(\.nextFeedAttemptAt, date.addingTimeInterval(60), to: record)
            }
        case .modified(let podcast, let metadata):
            let refreshedFeedID = record.feedID
            let oldRows = try fetch(FetchDescriptor<StoredEpisodeRecord>(
                predicate: #Predicate { $0.feedID == refreshedFeedID }
            ), in: context)
            let previousIDs = Set(oldRows.map(\.stableID))
            let newestPublished = oldRows.compactMap(\.publicationDate).max()
            let baselineReady = record.notificationBaselineReady
            Self.assign(\.title, podcast.title, to: record)
            Self.assign(\.author, podcast.author, to: record)
            Self.assign(\.podcastDescription, podcast.description, to: record)
            Self.assign(\.artworkURL, podcast.artworkURL?.absoluteString, to: record)
            Self.assign(\.websiteURL, podcast.websiteURL?.absoluteString, to: record)
            Self.assign(\.categoriesData, try JSONEncoder().encode(podcast.categories), to: record)
            Self.assign(\.copyright, podcast.copyright, to: record)
            // A feed's guid can change: a publisher adds one, or migrates the show and keeps the old URL's guid, and a
            // proxied feed now carries the publisher's. Take the feed's, and move the podcast's settings with it.
            let proxied = URL(string: record.effectiveURL).flatMap(ProxiedFeedURL.original(of:)) != nil
            let previousGUID = Self.podcastGUID(of: record)
            Self.assign(\.podcastGUID, podcast.guid, to: record)
            let currentGUID = Self.podcastGUID(of: record)
            if previousGUID != currentGUID { podcastGUIDMerges[previousGUID] = currentGUID }
            // Refreshed from the original while the proxy was unreachable: the record keeps the proxied address.
            let fellBack = proxied && ProxiedFeedURL.original(of: podcast.effectiveURL) == nil
            // The marker counts from a proxied feed alone: a publisher's own feed must not lock itself out.
            if !fellBack {
                let marked = ProxiedFeedURL.original(of: podcast.effectiveURL) != nil
                Self.assign(\.provider, marked ? podcast.provider : nil, to: record)
            }
            if !fellBack, let url = FeedURLNormalizer.normalize(podcast.effectiveURL) {
                let aliasID = ["feed", "", url.absoluteString].joined(separator: "|")
                let aliased = try fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                    predicate: #Predicate { $0.stableID == aliasID }
                ), in: context).first?.targetID == record.feedID
                if !aliased || record.effectiveURL == url.absoluteString {
                    record.effectiveURL = url.absoluteString
                }
                try insertAlias(kind: "feed", url: url, feedID: nil, target: record.feedID)
            }
            updateFeedMetadata(record, metadata: metadata)
            let rows = try upsert(
                podcast.episodes, feedID: record.feedID, language: podcast.language, stored: oldRows
            )
            // Only this feed's episodes arrived, so only actions waiting on this feed can resolve now.
            if let account = try fetch(FetchDescriptor<StoredSyncAccountRecord>(), in: context).first,
               let generation = UUID(uuidString: account.generation) {
                _ = try applyRemoteActions(
                    [], generation: generation, serverTime: nil, activeEpisodeID: nil, scopedTo: record.feedID
                )
            }
            for episode in rows where !previousIDs.contains(episode.stableID) {
                result.newEpisodes += 1
                guard baselineReady && notificationsEnabled && alertsAuthorized
                    && episode.furthestProgress == 0 && episode.playedState != true
                    && (episode.publicationDate == nil || newestPublished == nil
                        || episode.publicationDate! >= newestPublished!) else { continue }
                result.queuedAlerts += 1
                let notification = SchemaV6.StoredEpisodeNotificationRecord()
                notification[keyPath: \.key] = episode.stableID
                notification.feedID = record.feedID
                notification.discoveredAt = date
                context.insert(notification)
            }
            if result.newEpisodes > 0 && result.queuedAlerts == 0 {
                result.alertSkipReason = !notificationsEnabled ? "notifications off"
                    : !baselineReady ? "first check (baseline)"
                    : !alertsAuthorized ? "permission not granted" : "older or already played"
            }
            record.notificationBaselineReady = true
            record.lastFeedCheckedAt = date
            record.feedFailureCount = 0
            record.nextFeedAttemptAt = date.addingTimeInterval(3600)
        }
        if case .modified = outcome, record.isSubscribed {
            try mergeDuplicatePodcasts()
        }
        try saveAndPublish(publishLibraryList: true)
        return result
    }

    func notificationIdentifiers(for feedID: FeedID) throws -> [String] {
        try fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>(), in: context)
            .filter { $0.feedID == feedID.rawValue }
            .map { Self.notificationIdentifier(key: $0[keyPath: \.key]) }
    }

    private static func notificationIdentifier(key: String) -> String {
        "episode." + SHA256.hash(data: Data(key.utf8)).hex
    }

    func pendingNotificationCandidates(enabledFeeds: Set<FeedID>) throws -> [EpisodeNotificationCandidate] {
        let rows = try fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>(
            predicate: #Predicate { $0.deliveryStateRaw == "pending" }
        ), in: context)
        guard !rows.isEmpty else { return [] }
        let keys = rows.map { $0[keyPath: \.key] }
        let episodes = Dictionary(
            try fetch(FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { keys.contains($0.stableID) }), in: context)
                .map { ($0.stableID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let podcasts = Dictionary(
            try fetch(FetchDescriptor<StoredPodcastRecord>(), in: context).map { ($0.feedID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return rows.compactMap { row in
            guard let episode = episodes[row[keyPath: \.key]],
                  let podcast = podcasts[row.feedID],
                  podcast.isSubscribed && enabledFeeds.contains(FeedID(rawValue: row.feedID)),
                  episode.playedState != true && episode.furthestProgress == 0 else { return nil }
            return EpisodeNotificationCandidate(
                episodeID: Self.episodeID(episode), feedID: FeedID(rawValue: row.feedID),
                title: episode.title, podcastTitle: podcast.title,
                requestIdentifier: Self.notificationIdentifier(key: row[keyPath: \.key])
            )
        }
    }

    func notificationEligibility(id: EpisodeID, enabledFeeds: Set<FeedID>) throws -> Bool {
        try pendingNotificationCandidates(enabledFeeds: enabledFeeds).contains { $0.episodeID == id }
    }

    func markNotificationSubmitted(id: EpisodeID, enabledFeeds: Set<FeedID>) throws -> Bool {
        guard try notificationEligibility(id: id, enabledFeeds: enabledFeeds) else { return false }
        let identifier = Self.episodeIDString(id)
        guard let row = try fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>(), in: context)
            .first(where: { $0[keyPath: \.key] == identifier && $0.deliveryStateRaw == "pending" })
        else { return false }
        row.deliveryStateRaw = "submitted"
        try saveAndPublish(publishSnapshot: false)
        return true
    }
}

extension Sequence where Element == UInt8 {
    /// Lowercase hex, two digits per byte.
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
// swiftlint:enable file_length
