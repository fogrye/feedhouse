import CryptoKit
import Foundation
import PodKnotCore
import SwiftData

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
actor LibraryDatabase {
    private typealias StoredPodcastRecord = SchemaV8.StoredPodcastRecord
    private typealias StoredEpisodeRecord = SchemaV9.StoredEpisodeRecord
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
    // Each submitted operation owns one commit; repository methods only request publication.
    private var pendingSave = false
    private var pendingSnapshot = false
    private var pendingLibraryList = false
    private var pendingUpdatedSnapshot: LibrarySnapshot?

    nonisolated static func defaultStoreURL() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appendingPathComponent("Library.store")
    }

    func open(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (@Sendable () throws -> Void)? = nil
    ) throws -> LibraryDatabaseResult<LibrarySnapshot> {
        precondition(openedContext == nil, "LibraryDatabase can only be opened once")
        let schema = Schema(versionedSchema: SchemaV9.self)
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
            migrationPlan: PodKnotMigrationPlan.self,
            configurations: [configuration]
        )
        let context = ModelContext(container)
        context.autosaveEnabled = false
        do {
            let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            let markers = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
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
            let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            let accounts = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>())
            for account in accounts where account.serverKindRaw == nil && !account.needsFullRepair {
                account.needsFullRepair = true
                changed = true
            }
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
            let existingAliases = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
            var aliasIdentifiers = Set(existingAliases.map(\.stableID))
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
            for podcast in podcasts {
                insertAlias(kind: "feed", url: podcast.requestedURL, feedID: nil, target: podcast.feedID)
                insertAlias(kind: "feed", url: podcast.effectiveURL, feedID: nil, target: podcast.feedID)
            }
            for episode in episodes {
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
        let initialSnapshot = try Self.makeSnapshot(context)
        let initialList = LibraryListProjection.make(initialSnapshot)
        self.container = container
        openedContext = context
        self.saveHook = saveHook
        snapshot = initialSnapshot
        libraryList = initialList
        return LibraryDatabaseResult(
            value: initialSnapshot,
            changes: nil,
            libraryList: initialList,
            syncRequests: [],
            listeningChanges: []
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
        do {
            let value = try operation(self)
            if pendingSave {
                let preparedSnapshot = try pendingSnapshot
                    ? pendingUpdatedSnapshot ?? Self.makeSnapshot(context) : nil
                let sessionChanged = preparedSnapshot.map {
                    $0.current != snapshot.current || $0.queue != snapshot.queue
                } ?? false
                let preparedList = pendingLibraryList || sessionChanged
                    ? preparedSnapshot.map(LibraryListProjection.make) : nil
                do {
                    try saveHook?()
                    try context.save()
                } catch {
                    throw LibraryStoreError.saveFailed
                }
                // Only slices that actually differ are published, and the comparison happens here, off the
                // main actor, so writes that leave what the library shows unchanged notify no one.
                if let preparedSnapshot {
                    let changes = LibrarySnapshotChanges(from: snapshot, to: preparedSnapshot)
                    snapshot = preparedSnapshot
                    if !changes.isEmpty { publishedChanges = changes }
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
                listeningChanges: listeningChanges
            )
            publishedChanges = nil
            pendingSave = false
            pendingSnapshot = false
            pendingLibraryList = false
            pendingUpdatedSnapshot = nil
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            listeningChanges.removeAll(keepingCapacity: true)
            return result
        } catch {
            context.rollback()
            publishedChanges = nil
            pendingSave = false
            pendingSnapshot = false
            pendingLibraryList = false
            pendingUpdatedSnapshot = nil
            publishedLibraryList = nil
            syncRequests.removeAll(keepingCapacity: true)
            listeningChanges.removeAll(keepingCapacity: true)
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

    func removeSyncAccount() throws {
        for account in try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()) {
            context.delete(account)
        }
        try deleteAccountScopedSyncRows()
        try saveAndPublish(publishSnapshot: false)
    }


    private func requireGeneration(_ expectedGeneration: UUID) throws {
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first else {
            throw LibraryStoreError.syncAccountUnavailable
        }
        guard account.generation == expectedGeneration.uuidString else {
            throw CancellationError()
        }
    }


    func unfollow(feedID: FeedID) throws {
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == feedID.rawValue
        }) else {
            return
        }

        record.isSubscribed = false
        try suppressNotifications(feedID: record.feedID)
        let syncNeeded = try upsertSyncMarker(domain: .subscriptions, entityID: record.feedID)
        try saveAndPublish(publishLibraryList: true)
        if syncNeeded {
            syncRequests.append(LibrarySyncRequest(domain: .subscriptions, urgency: .immediate))
        }
    }

    func commitRemoteSubscriptions(
        additions: [URL], removals: [URL], cursor: Int?,
        pulledAt: Date, isFullPull: Bool = false, expectedGeneration: UUID
    ) throws -> [FeedID] {
        try requireGeneration(expectedGeneration)
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
        let additions = Set(additions.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let removals = Set(removals.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let records = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        var subscribed = [FeedID]()
        for address in additions {
            guard let url = URL(string: address) else { continue }
            let record = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
            try reconcileSubscription(record, incoming: true, generation: expectedGeneration)
            if record.isSubscribed { subscribed.append(FeedID(rawValue: record.feedID)) }
        }
        for address in removals {
            guard let url = URL(string: address), let record = try podcastRecord(matching: url) else { continue }
            try reconcileSubscription(record, incoming: false, generation: expectedGeneration)
        }
        if isFullPull {
            for record in records where !additions.contains(record.requestedURL)
                && !additions.contains(record.effectiveURL) {
                try reconcileSubscription(record, incoming: false, generation: expectedGeneration)
            }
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

    private func reconcileSubscription(
        _ record: StoredPodcastRecord, incoming: Bool, generation: UUID
    ) throws {
        let row = try context.fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>())
            .first { $0.generation == generation.uuidString && $0.feedID == record.feedID }
        let previous = row?.serverSubscribed
        let pending = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
            .filter { $0.generation == generation.uuidString
                && $0.domainRaw == GPodderSyncDomain.subscriptions.rawValue
                && $0.entityID == record.feedID }
        if pending.isEmpty {
            if previous != incoming && !(previous == nil && !record.isSubscribed) {
                record.isSubscribed = incoming
                if incoming { record.notificationBaselineReady = false }
                else { try suppressNotifications(feedID: record.feedID) }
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
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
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


    func commitSyncBaseline(
        configuration: GPodderConfiguration, generation: UUID, credentialKey: String,
        serverKindRaw: String, actionCursorSupported: Bool?,
        subscriptions: GPodderSubscriptionPullResult,
        actions: GPodderEpisodeActionPullResult,
        activeEpisodeID: EpisodeID?, at date: Date
    ) throws -> SyncAccountSnapshot {
        let serverURLs = Set(subscriptions.add.compactMap(FeedURLNormalizer.normalize).map(\.absoluteString))
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        for old in try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()) { context.delete(old) }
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
        for podcast in podcasts {
            let onServer = serverURLs.contains(podcast.requestedURL)
                || serverURLs.contains(podcast.effectiveURL)
            if !podcast.isSubscribed && podcast.localSubscriptionRevision == 0 && onServer {
                podcast.isSubscribed = true
                podcast.notificationBaselineReady = false
            }
            if podcast.isSubscribed != onServer {
                _ = try upsertSyncMarker(domain: .subscriptions, entityID: podcast.feedID,
                                         modifiedAt: podcast.localSubscriptionChangedAt ?? date)
            }
            try setServerSubscription(podcast.feedID, membership: onServer, generation: generation)
        }
        for raw in serverURLs {
            guard let url = URL(string: raw) else { continue }
            let record = try podcastRecord(matching: url) ?? makePodcastStub(url: url)
            if !podcasts.contains(where: { $0.feedID == record.feedID }) {
                record.isSubscribed = true
                try setServerSubscription(record.feedID, membership: true, generation: generation)
            }
        }
        // Only listening that existed here before the merge is local work to upload; state the server
        // just supplied must not be echoed back under this device.
        let locallyListened = Set(try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .filter { $0.furthestProgress > 0 || $0.playedState == true || $0.lastLocalExplicitAt != nil }
            .map(\.stableID))
        _ = try applyRemoteActions(
            actions.actions, generation: generation, serverTime: actions.responseServerTime,
            activeEpisodeID: activeEpisodeID
        )
        for episode in try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        where locallyListened.contains(episode.stableID) {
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
        let alias = try? context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
            .first { $0.stableID == identifier }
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
            existing.podcastGUID = podcast.guid
            existing.notificationBaselineReady = false
            existing.nextFeedAttemptAt = nil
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
        record.podcastGUID = podcast.guid
        context.insert(record)
        return FollowRecordResult(
            record: record,
            outcome: .followed(FeedID(rawValue: record.feedID))
        )
    }

    func follow(_ podcast: Podcast) throws -> FollowOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }

        let aliases = Set([requestedURL.absoluteString, effectiveURL.absoluteString])
        let known = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
            .filter { $0.kindRaw == "feed" && aliases.contains($0.normalizedURL) }
        let aliasTargets = Set(known.map(\.targetID))
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let follow = followRecord(
            for: podcast,
            requestedURL: requestedURL,
            effectiveURL: effectiveURL,
            matching: aliases.union(podcasts.filter { aliasTargets.contains($0.feedID) }
                .map(\.requestedURL)),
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
        try insertAlias(kind: "feed", url: requestedURL, feedID: nil, target: record.feedID)
        try insertAlias(kind: "feed", url: effectiveURL, feedID: nil, target: record.feedID)
        try upsert(podcast.episodes, feedID: record.feedID, language: podcast.language)
        let syncNeeded: Bool
        if case .followed = follow.outcome {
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
        try savePlaybackMetadata(PlaybackSessionMetadata(
            queue: episodeIDs, rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline, sleepEndEpisode: snapshot.sleepEndEpisode,
            pausedAt: snapshot.pausedAt
        ))
    }

    func savePlaybackMetadata(_ metadata: PlaybackSessionMetadata) throws {
        let queue = QueueState(current: snapshot.current, upcoming: metadata.queue).upcoming
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let ids = Set(records.map(\.stableID))
        for id in queue where !ids.contains(Self.episodeIDString(id)) {
            throw LibraryStoreError.unknownEpisode(id)
        }
        if let end = metadata.sleepEndEpisode, !ids.contains(Self.episodeIDString(end)) {
            throw LibraryStoreError.unknownEpisode(end)
        }
        let positions = Dictionary(uniqueKeysWithValues: queue.enumerated().map {
            (Self.episodeIDString($0.element), $0.offset)
        })
        for record in records {
            record.queuePosition = positions[record.stableID]
        }
        let playback = try playbackRecord()
        playback.rate = metadata.rate.isFinite && metadata.rate > 0 ? metadata.rate : 1
        playback.sleepDeadline = metadata.sleepDeadline
        playback.sleepEndEpisodeKey = metadata.sleepEndEpisode.map(Self.episodeIDString)
        playback.pausedAt = metadata.pausedAt
        try saveAndPublish(publishSnapshot: true)
    }

    private func playbackRecord() throws -> StoredPlaybackRecord {
        if let record = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first {
            return record
        }
        let record = StoredPlaybackRecord()
        context.insert(record)
        return record
    }

    func selectPlaybackEpisode(_ episodeID: EpisodeID?) throws -> PlaybackSelection? {
        let key = episodeID.map(Self.episodeIDString)
        let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .first { $0.stableID == key }
        if let episodeID, record == nil { throw LibraryStoreError.unknownEpisode(episodeID) }
        let playback = try playbackRecord()
        if playback.currentEpisodeKey != key {
            playback.currentEpisodeKey = key
            playback.sessionRevision += 1
            playback.didReachEnd = false
            playback.pausedAt = nil
            playback.position = record?.progress ?? 0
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

    func savePlaybackCheckpoint(_ checkpoint: PlaybackCheckpoint, metadata: PlaybackSessionMetadata) throws {
        let playback = try playbackRecord()
        let key = Self.episodeIDString(checkpoint.token.episodeID)
        let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .first { $0.stableID == key }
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
                syncRequests.append(LibrarySyncRequest(
                    domain: .playback, urgency: checkpoint.reason == .periodic ? .deferred : .immediate
                ))
            }
        }
        let queue = QueueState(current: snapshot.current, upcoming: metadata.queue).upcoming
        let ids = Set(try context.fetch(FetchDescriptor<StoredEpisodeRecord>()).map(\.stableID))
        for item in queue where !ids.contains(Self.episodeIDString(item)) {
            throw LibraryStoreError.unknownEpisode(item)
        }
        let positions = Dictionary(uniqueKeysWithValues: queue.enumerated().map {
            (Self.episodeIDString($0.element), $0.offset)
        })
        for item in try context.fetch(FetchDescriptor<StoredEpisodeRecord>()) {
            item.queuePosition = positions[item.stableID]
        }
        playback.rate = metadata.rate.isFinite && metadata.rate > 0 ? metadata.rate : 1
        playback.sleepDeadline = metadata.sleepDeadline
        playback.sleepEndEpisodeKey = metadata.sleepEndEpisode.map(Self.episodeIDString)
        if valid && [.pause, .background, .switchEpisode, .ended].contains(checkpoint.reason),
           let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
           let generation = UUID(uuidString: account.generation) {
            _ = try applyRemoteActions(
                [], generation: generation, serverTime: nil, activeEpisodeID: nil,
                releasingPlaybackBoundaryFor: checkpoint.token.episodeID
            )
        }
        // Periodic checkpoints run every minute while playing. Patching the one episode and the session
        // keeps every other episode's (bridged) strings identical, so publishing skips a full rebuild and
        // the store's equality check doesn't compare every title and description in the library.
        let updatedSnapshot = checkpoint.reason == .periodic && valid
            ? record.flatMap { snapshot.replacingEpisode(Self.storedEpisodes(from: [$0])[0]) }?
                .replacingPlaybackSession(
                    position: playback.position,
                    queue: queue,
                    rate: playback.rate,
                    sleepDeadline: playback.sleepDeadline,
                    sleepEndEpisode: metadata.sleepEndEpisode,
                    didReachEnd: playback.didReachEnd,
                    pausedAt: playback.pausedAt
                )
            : nil
        try saveAndPublish(updatedSnapshot: updatedSnapshot, publishLibraryList: valid)
    }

    func beginListeningPass(_ episodeID: EpisodeID, at date: Date) throws -> ListeningState {
        let key = Self.episodeIDString(episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .first(where: { $0.stableID == key }) else { throw LibraryStoreError.unknownEpisode(episodeID) }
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
        syncRequests.append(LibrarySyncRequest(domain: .playback, urgency: .immediate))
        return state
    }

    func recordMediaDuration(_ duration: TimeInterval, for episodeID: EpisodeID) throws {
        guard duration.isFinite && duration > 0 else { return }
        let key = Self.episodeIDString(episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .first(where: { $0.stableID == key }) else { throw LibraryStoreError.unknownEpisode(episodeID) }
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
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        )).first else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        record.downloadRelativePath = metadata?.relativePath
        record.downloadByteCount = metadata?.byteCount
        var downloads = snapshot.downloads
        downloads[episodeID] = metadata
        try saveAndPublish(updatedSnapshot: snapshot.replacingEpisode(
            Self.storedEpisodes(from: [record])[0], downloads: downloads
        ))
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) throws {
        let episodeKey = Self.episodeIDString(episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.stableID == episodeKey }
        )).first else {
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
        syncRequests.append(LibrarySyncRequest(domain: .playback, urgency: .immediate))
    }

    /// The active player owns its cursor. Defer incoming state until its playback boundary.
    func applyCompanionListening(_ update: CompanionListeningUpdate, activeEpisodeID: EpisodeID?) throws -> Bool {
        guard activeEpisodeID != update.episodeID else { return false }
        let key = Self.episodeIDString(update.episodeID)
        guard let record = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
            .first(where: { $0.stableID == key }) else { return false }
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
        if try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first != nil {
            let kind = changedPass ? "reset" : next.isPlayed && !old.isPlayed ? "completion" : "checkpoint"
            try enqueueListeningIntent(record, kind: kind, at: next.updatedAt!)
            // The gPodder outbox has whole-second timestamps. Keep the original
            // companion cursor precision for stale/duplicate reconciliation.
            Self.updateListening(record, state: next)
            syncRequests.append(LibrarySyncRequest(domain: .playback, urgency: .immediate))
        }
        listeningChanges.append(EpisodeListeningChange(
            episodeID: update.episodeID, origin: .companion,
            oldControlRevision: record.controlRevision - (changedPass ? 1 : 0),
            newControlRevision: record.controlRevision, oldState: old, newState: next
        ))
        try saveAndPublish(publishLibraryList: true)
        return true
    }

    @discardableResult
    private func upsert(_ episodes: [Episode], feedID: String, language: String?) throws -> [StoredEpisodeRecord] {
        var records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(
            predicate: #Predicate { $0.feedID == feedID }
        ))
        let existing = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let enclosureAliases = Set(try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
            .filter { $0.kindRaw == "episode" && $0.feedID == feedID }
            .map { $0.targetID + "|" + $0.normalizedURL })
        let chapterEncoder = JSONEncoder()

        for (sourceOrder, episode) in episodes.enumerated() {
            let episodeID = EpisodeID(feedID: FeedID(rawValue: feedID), guid: episode.guid)
            let stableID = Self.episodeIDString(episodeID)
            let record = existing[stableID] ?? StoredEpisodeRecord()
            if existing[stableID] == nil {
                context.insert(record)
                records.append(record)
                record.listenPassID = UUID().uuidString
            }

            record.stableID = stableID
            record.feedID = feedID
            record.guid = episode.guid
            record.title = episode.title
            record.author = episode.author
            record.episodeDescription = episode.description
            let suppliedEnclosure = episode.enclosureURL.absoluteString
            if existing[stableID] == nil || record.enclosureURL == suppliedEnclosure
                || !enclosureAliases.contains(stableID + "|" + suppliedEnclosure) {
                record.enclosureURL = suppliedEnclosure
            }
            // A refetch that omits <pubDate> must not erase the date an earlier fetch supplied.
            record.publicationDate = episode.publicationDate ?? record.publicationDate
            if ProgressRules.hasKnownDuration(episode.duration) || !ProgressRules.hasKnownDuration(record.duration) {
                record.duration = episode.duration
            }
            try promoteCompletionIntent(for: record)
            record.artworkURL = episode.artworkURL?.absoluteString
            record.sourceOrder = sourceOrder
            record.chaptersData = try chapterEncoder.encode(episode.chapters)
            record.transcriptsData = episode.transcripts.isEmpty ? nil : try chapterEncoder.encode(episode.transcripts)
            record.language = language
            try insertAlias(
                kind: "episode", url: episode.enclosureURL,
                feedID: feedID, target: stableID
            )
        }
        return records
    }
    private func podcastRecord(matching podcastURL: URL) throws -> StoredPodcastRecord? {
        let address = podcastURL.absoluteString
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        if let record = podcasts.first(where: { $0.requestedURL == address || $0.effectiveURL == address }) {
            return record
        }
        let alias = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
            .first { $0.kindRaw == "feed" && $0.normalizedURL == address }
        return podcasts.first { $0.feedID == alias?.targetID }
    }
    private func insertAlias(kind: String, url: URL, feedID: String?, target: String) throws {
        guard let normalized = FeedURLNormalizer.normalize(url)?.absoluteString else { return }
        let identifier = [kind, feedID ?? "", normalized].joined(separator: "|")
        let aliases = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
        if aliases.contains(where: { $0.stableID == identifier }) { return }
        let alias = SchemaV6.StoredURLAliasRecord()
        alias.stableID = identifier
        alias.kindRaw = kind
        alias.normalizedURL = normalized
        alias.feedID = feedID
        alias.targetID = target
        context.insert(alias)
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
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation),
              let podcast = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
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
        let action = GPodderEpisodeAction(
            podcast: podcast.effectiveURL, episode: episode.enclosureURL, guid: episode.guid,
            action: "play", timestamp: wireTime,
            position: position, started: total.map { _ in 0 }, total: total,
            device: account.deviceID
        )
        let payload = try JSONEncoder().encode(SyncOutboxEvent(
            version: 1, subscribedURL: nil, isSubscribed: nil, action: action
        ))
        let markers = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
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

    private func promoteCompletionIntent(for episode: StoredEpisodeRecord) throws {
        guard episode.playedState == true,
              let duration = episode.observedDuration ?? episode.duration,
              duration.isFinite && duration > 0 else { return }
        let markers = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
            .filter { $0.entityID == episode.stableID && $0.passID == episode.listenPassID
                && $0.kindRaw == "completion" && $0.blockedReason == "durationUnavailable"
                && $0.batchID == nil }
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation) else { return }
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
            guard let podcast = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
                .first(where: { $0.feedID == entityID }) else { return false }
            if advancing {
                podcast.localSubscriptionRevision += 1
                podcast.localSubscriptionChangedAt = modifiedAt
            }
        }
        guard let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
              let generation = UUID(uuidString: account.generation) else { return false }
        if domain == .playback {
            guard let episode = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                .first(where: { $0.stableID == entityID }) else { return false }
            try enqueueListeningIntent(episode, kind: "checkpoint", at: modifiedAt)
            return true
        }
        guard let podcast = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .first(where: { $0.feedID == entityID }) else { return false }
        for marker in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
        where marker.generation == account.generation && marker.domainRaw == domain.rawValue
            && marker.entityID == entityID && marker.batchID == nil {
            context.delete(marker)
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
        for row in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>()) { context.delete(row) }
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>()) {
            context.delete(row)
        }
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>()) {
            context.delete(row)
        }
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>()) { context.delete(row) }
    }

    private func rollbackChanges() {
        context.rollback()
    }


    private static func wholeSeconds(_ value: TimeInterval) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= TimeInterval(Int.max) ? Int.max : Int(value)
    }

    private func saveAndPublish(
        publishSnapshot: Bool = true,
        updatedSnapshot: LibrarySnapshot? = nil,
        publishLibraryList: Bool = false
    ) throws {
        pendingUpdatedSnapshot = pendingSave ? nil : updatedSnapshot
        pendingSave = true
        pendingSnapshot = pendingSnapshot || publishSnapshot || publishLibraryList
        pendingLibraryList = pendingLibraryList || publishLibraryList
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
            copyright: record.copyright,
            podcastGUID: record.podcastGUID
                ?? URL(string: record.effectiveURL).map(PodcastGUID.derived(from:)) ?? record.feedID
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
        let downloads = LibrarySnapshot.downloadMetadata(from: episodes)

        let feedSchedules = Dictionary(podcastRecords.map {
            (FeedID(rawValue: $0.feedID),
             FeedSchedule(lastCheckedAt: $0.lastFeedCheckedAt, nextAttemptAt: $0.nextFeedAttemptAt))
        }, uniquingKeysWith: { first, _ in first })

        return LibrarySnapshot(
            podcasts: podcasts,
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
        )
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
                    duration: record.observedDuration ?? record.duration,
                    artworkURL: record.artworkURL.flatMap(URL.init(string:)),
                    progress: record.progress,
                    listening: listeningState(record),
                    controlRevision: record.controlRevision,
                    lastListenedAt: record.lastListenedAt,
                    download: download,
                    chaptersData: record.chaptersData,
                    transcriptsData: record.transcriptsData,
                    language: record.language
                )
            }
    }
    private static func listeningState(_ record: StoredEpisodeRecord) -> ListeningState {
        ListeningState(
            passID: UUID(uuidString: record.listenPassID ?? "") ?? UUID(),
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
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>(predicate: #Predicate { $0.feedID == key }))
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
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
        account.credentialKey = pointer
        try saveAndPublish(publishSnapshot: false)
    }

    func updateSyncAccountCapabilities(
        serverKindRaw: String, actionCursorSupported: Bool?, expectedGeneration: UUID
    ) throws {
        try requireGeneration(expectedGeneration)
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
        account.serverKindRaw = serverKindRaw
        account.actionCursorSupported = actionCursorSupported
        try saveAndPublish(publishSnapshot: false)
    }
    func advanceExchangeDomain(expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
        account.nextExchangeDomainRaw = account.nextExchangeDomainRaw == "subscriptions"
            ? "playback" : "subscriptions"
        try saveAndPublish(publishSnapshot: false)
    }
    func finishFullRepair(at date: Date, expectedGeneration: UUID) throws {
        try requireGeneration(expectedGeneration)
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
        account.needsFullRepair = false
        account.lastFullActionPull = date
        try saveAndPublish(publishSnapshot: false)
    }
    private func setServerSubscription(_ feedID: String, membership: Bool, generation: UUID) throws {
        let identifier = generation.uuidString + "|" + feedID
        let rows = try context.fetch(FetchDescriptor<SchemaV6.StoredSyncSubscriptionRecord>())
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
        let generation = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first?.generation
        let domains = try context.fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>())
        let markers = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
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
        let rows = try context.fetch(FetchDescriptor<SchemaV6.StoredSyncDomainRecord>())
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
        let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first!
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
        return try context.fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>())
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
        let rows = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
            .filter { $0.generation == expectedGeneration.uuidString && $0.domainRaw == domain.rawValue }
            .sorted { ($0.entityID, $0.modifiedAt, $0.markerIdentifier)
                < ($1.entityID, $1.modifiedAt, $1.markerIdentifier) }
        let claimed = Set(rows.filter { $0.batchID != nil }.map(\.entityID))
        let deferred = Set<String>(try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>())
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
        let selected = Array(rows.filter { $0.batchID == nil && !claimed.contains($0.entityID)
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
            let kind = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first?.serverKindRaw
            let actions = events.compactMap { $0.action }.map { action in
                if kind == GPodderServerKind.nextcloud.rawValue && action.action == "new" {
                    return GPodderEpisodeAction(
                        podcast: action.podcast, episode: action.episode, guid: action.guid,
                        action: "play", timestamp: action.timestamp, position: 0,
                        started: action.total.map { _ in 0 }, total: action.total, device: action.device
                    )
                }
                return action
            }
            guard actions.count == selected.count else { throw LibraryStoreError.saveFailed }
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
        for row in try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
        where row.batchID == batchID.uuidString && row.generation == expectedGeneration.uuidString {
            row.batchID = nil
        }
        context.delete(batch)
        try saveAndPublish(publishSnapshot: false)
    }

    private func syncBatchRecord(_ id: UUID) throws -> SchemaV6.StoredSyncBatchRecord? {
        try context.fetch(FetchDescriptor<SchemaV6.StoredSyncBatchRecord>())
            .first { $0[keyPath: \.key] == id.uuidString }
    }

    func reconcileSyncBatch(batchID: UUID, expectedGeneration: UUID) throws -> SyncCapturedBatch? {
        try requireGeneration(expectedGeneration)
        guard let batch = try syncBatchRecord(batchID) else { return nil }
        let claimed = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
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
        let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let deferredEntities = Set<String>(try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>())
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
        let heads = try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>())
        var mustRecapture = false
        var retired = Set<String>()
        for row in claimed {
            guard row.domainRaw == GPodderSyncDomain.playback.rawValue,
                  let episode = episodes.first(where: { $0.stableID == row.entityID }),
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
        let claimed = try context.fetch(FetchDescriptor<StoredSyncMarkerRecord>())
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
                    ? try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                        .first { $0.stableID == row.entityID }?.feedID : nil
                let identifier = [kind, feedID ?? "", normalized.absoluteString].joined(separator: "|")
                let aliases = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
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
                    if let podcast = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
                        .first(where: { $0.feedID == row.entityID }) {
                        podcast.effectiveURL = normalized.absoluteString
                        changedURL = true
                    }
                } else if let episode = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                    .first(where: { $0.stableID == row.entityID }) {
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
    private func applyRemoteActions(
        _ actions: [GPodderEpisodeAction], generation: UUID,
        serverTime: Date?, activeEpisodeID: EpisodeID?,
        releasingPlaybackBoundaryFor boundaryEpisodeID: EpisodeID? = nil
    ) throws -> Bool {
        let lookup = try remoteEpisodeActionLookup()
        let inbox = try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>())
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
        let rows = try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionRecord>())
            .filter { $0.generation == generation.uuidString }
            .map { row -> (row: SchemaV6.StoredRemoteActionRecord, action: GPodderEpisodeAction,
                           event: ListeningEvent) in
                let action = try JSONDecoder().decode(GPodderEpisodeAction.self, from: row.encodedAction)
                guard let event = GPodderReconciler.listeningEvent(
                    for: action, responseServerTime: row.responseServerTime
                ) else { throw LibraryStoreError.saveFailed }
                return (row, action, event)
            }
            .sorted { ListeningRules.remoteEventPrecedes($0.event, $1.event) }
        var headRows = try context.fetch(FetchDescriptor<SchemaV6.StoredRemoteActionHeadRecord>())
        var deferredEpisodes = Set<EpisodeID>()
        for (row, action, event) in rows {
            guard let url = URL(string: row.podcastURL),
                  let podcast = try podcastRecord(matching: url),
                  let episode = remoteEpisodeRecord(for: action, podcast: podcast, lookup: lookup)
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
                    let playback = try playbackRecord()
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
        try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .filter { record in
                record.isSubscribed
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
                    validators: FeedRequestValidators(etag: record.etag, lastModified: record.lastModified)
                )
            }
    }

    func nextFeedRefreshDate(now: Date) throws -> Date? {
        try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .filter(\.isSubscribed)
            .map { max($0.nextFeedAttemptAt ?? now, $0.retryAfter ?? .distantPast) }
            .min()
    }

    func beginFeedAttempt(feedID: FeedID, at date: Date, force: Bool) throws -> Bool {
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .first(where: { $0.feedID == feedID.rawValue }),
              record.isSubscribed,
              record.retryAfter == nil || record.retryAfter! <= date,
              force || record.nextFeedAttemptAt == nil || record.nextFeedAttemptAt! <= date
        else { return false }
        record.lastFeedAttemptAt = date
        try saveAndPublish(publishSnapshot: false)
        return true
    }

    /// Whether a podcast notifies is a user setting kept outside the library (`NotificationPreferences`); this
    /// only updates the library's notification state for the change: a fresh baseline and an early check when
    /// turned on, pending alerts suppressed when turned off.
    func notificationsChanged(_ enabled: Bool, for feedID: FeedID) throws {
        guard let podcast = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .first(where: { $0.feedID == feedID.rawValue }) else { return }
        if enabled { podcast.notificationBaselineReady = false; podcast.nextFeedAttemptAt = nil }
        else { try suppressNotifications(feedID: podcast.feedID) }
        try saveAndPublish()
    }

    /// Podcasts whose notifications were on when the choice was stored in the library, before it became a setting.
    func legacyNotificationFeeds() throws -> [FeedID] {
        try context.fetch(FetchDescriptor<StoredPodcastRecord>())
            .filter { $0.isSubscribed && $0.notificationsEnabled }
            .map { FeedID(rawValue: $0.feedID) }
    }

    private func suppressNotifications(feedID: String) throws {
        for row in try context.fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>())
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
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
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
            updateFeedMetadata(record, metadata: metadata)
            if hadValidators {
                record.lastFeedCheckedAt = date
                record.feedFailureCount = 0
                record.nextFeedAttemptAt = date.addingTimeInterval(3600)
                record.notificationBaselineReady = true
            } else {
                record.etag = nil
                record.lastModified = nil
                record.nextFeedAttemptAt = date.addingTimeInterval(60)
            }
        case .modified(let podcast, let metadata):
            let oldRows = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
                .filter { $0.feedID == record.feedID }
            let previousIDs = Set(oldRows.map(\.stableID))
            let newestPublished = oldRows.compactMap(\.publicationDate).max()
            let baselineReady = record.notificationBaselineReady
            record.title = podcast.title
            record.author = podcast.author
            record.podcastDescription = podcast.description
            record.artworkURL = podcast.artworkURL?.absoluteString
            record.websiteURL = podcast.websiteURL?.absoluteString
            record.categoriesData = try JSONEncoder().encode(podcast.categories)
            record.copyright = podcast.copyright
            record.podcastGUID = podcast.guid
            if let url = FeedURLNormalizer.normalize(podcast.effectiveURL) {
                let aliasID = ["feed", "", url.absoluteString].joined(separator: "|")
                let aliased = try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
                    predicate: #Predicate { $0.stableID == aliasID }
                )).first?.targetID == record.feedID
                if !aliased || record.effectiveURL == url.absoluteString {
                    record.effectiveURL = url.absoluteString
                }
                try insertAlias(kind: "feed", url: url, feedID: nil, target: record.feedID)
            }
            updateFeedMetadata(record, metadata: metadata)
            let rows = try upsert(podcast.episodes, feedID: record.feedID, language: podcast.language)
            if let account = try context.fetch(FetchDescriptor<StoredSyncAccountRecord>()).first,
               let generation = UUID(uuidString: account.generation) {
                _ = try applyRemoteActions([], generation: generation, serverTime: nil, activeEpisodeID: nil)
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
        try saveAndPublish(publishLibraryList: true)
        return result
    }
    func notificationIdentifiers(for feedID: FeedID) throws -> [String] {
        try context.fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>())
            .filter { $0.feedID == feedID.rawValue }
            .map { "episode." + SHA256.hash(data: Data($0[keyPath: \.key].utf8))
                .map { String(format: "%02x", $0) }.joined() }
    }

    func pendingNotificationCandidates(enabledFeeds: Set<FeedID>) throws -> [EpisodeNotificationCandidate] {
        let rows = try context.fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>())
        let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        return rows.filter { $0.deliveryStateRaw == "pending" }.compactMap { row in
            guard let episode = episodes.first(where: { $0.stableID == row[keyPath: \.key] }),
                  let podcast = podcasts.first(where: { $0.feedID == row.feedID }),
                  podcast.isSubscribed && enabledFeeds.contains(FeedID(rawValue: row.feedID)),
                  episode.playedState != true && episode.furthestProgress == 0 else { return nil }
            return EpisodeNotificationCandidate(
                episodeID: Self.episodeID(episode), feedID: FeedID(rawValue: row.feedID),
                title: episode.title, podcastTitle: podcast.title,
                requestIdentifier: "episode." + SHA256.hash(data: Data(row[keyPath: \.key].utf8))
                    .map { String(format: "%02x", $0) }.joined()
            )
        }
    }

    func notificationEligibility(id: EpisodeID, enabledFeeds: Set<FeedID>) throws -> Bool {
        try pendingNotificationCandidates(enabledFeeds: enabledFeeds).contains { $0.episodeID == id }
    }

    func markNotificationSubmitted(id: EpisodeID, enabledFeeds: Set<FeedID>) throws -> Bool {
        guard try notificationEligibility(id: id, enabledFeeds: enabledFeeds) else { return false }
        let identifier = Self.episodeIDString(id)
        guard let row = try context.fetch(FetchDescriptor<SchemaV6.StoredEpisodeNotificationRecord>())
            .first(where: { $0[keyPath: \.key] == identifier && $0.deliveryStateRaw == "pending" })
        else { return false }
        row.deliveryStateRaw = "submitted"
        try saveAndPublish(publishSnapshot: false)
        return true
    }
}
// swiftlint:enable file_length
