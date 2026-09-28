import Foundation
import SwiftData

enum SchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self, StoredEpisodeRecord.self, StoredPlaybackRecord.self,
        StoredSyncMarkerRecord.self, StoredSyncAccountRecord.self, StoredSyncDomainRecord.self,
        StoredSyncSubscriptionRecord.self, StoredURLAliasRecord.self, StoredRemoteActionRecord.self,
        StoredRemoteActionHeadRecord.self, StoredSyncBatchRecord.self, StoredEpisodeNotificationRecord.self
    ]

    @Model
    final class StoredPodcastRecord {
        @Attribute(.unique) var feedID: String
        var requestedURL: String
        var effectiveURL: String
        var title: String
        var author: String?
        var podcastDescription: String?
        var artworkURL: String?
        var categoriesData: Data?
        var websiteURL: String?
        var copyright: String?
        var followedOrder: Int
        var isSubscribed: Bool
        var etag: String?
        var lastModified: String?
        var cacheExpiration: Date?
        var retryAfter: Date?
        var localSubscriptionRevision: Int64 = 0
        var localSubscriptionChangedAt: Date?
        var notificationsEnabled: Bool = false
        var notificationBaselineReady: Bool = false
        var lastFeedCheckedAt: Date?
        var lastFeedAttemptAt: Date?
        var feedFailureCount: Int = 0
        var nextFeedAttemptAt: Date?

        init(
            feedID: String,
            requestedURL: String,
            effectiveURL: String,
            title: String,
            author: String?,
            podcastDescription: String?,
            artworkURL: String?,
            followedOrder: Int,
            isSubscribed: Bool = true
        ) {
            self.feedID = feedID
            self.requestedURL = requestedURL
            self.effectiveURL = effectiveURL
            self.title = title
            self.author = author
            self.podcastDescription = podcastDescription
            self.artworkURL = artworkURL
            self.followedOrder = followedOrder
            self.isSubscribed = isSubscribed
        }
    }

    @Model
    final class StoredEpisodeRecord {
        @Attribute(.unique) var stableID: String
        var feedID: String
        var guid: String
        var title: String
        var author: String?
        var episodeDescription: String?
        var enclosureURL: String
        var publicationDate: Date?
        var duration: TimeInterval?
        var artworkURL: String?
        var sourceOrder: Int
        var progress: TimeInterval
        var lastListenedAt: Date?
        var listenPassID: String?
        var listenPassStartedAt: Date?
        var furthestProgress: Double = 0
        var playedState: Bool?
        var completedAt: Date?
        var listeningUpdatedAt: Date?
        var lastLocalSeekAt: Date?
        var lastLocalExplicitAt: Date?
        var observedDuration: Double?
        var controlRevision: Int64 = 0
        var localRevision: Int64 = 0
        var lastLocalWireTimestamp: Int = 0
        var queuePosition: Int?
        var downloadRelativePath: String?
        var downloadByteCount: Int64?
        var chaptersData: Data?
        init() {
            stableID = ""
            feedID = ""
            guid = ""
            title = ""
            enclosureURL = ""
            sourceOrder = 0
            progress = 0
        }
    }

    @Model
    final class StoredPlaybackRecord {
        @Attribute(.unique) var stableID: String
        var currentEpisodeKey: String?
        var position: TimeInterval
        var rate: Double
        var sleepDeadline: Date?
        var sleepEndEpisodeKey: String?
        var sessionRevision: Int64 = 0
        var didReachEnd: Bool = false

        init() {
            stableID = "playback"
            position = 0
            rate = 1
        }
    }

    // Sync persistence

    @Model
    final class StoredSyncMarkerRecord {
        @Attribute(.unique) var key: String
        var generation: String
        var domainRaw: String
        var entityID: String
        var modifiedAt: Date
        var kindRaw: String?
        var localRevision: Int64 = 0
        var passID: String?
        var payloadData: Data?
        var blockedReason: String?
        var batchID: String?
        var evidenceUploaded: Bool = false

        init(markerKey: String, generation: UUID, domainRaw: String, entityID: String, modifiedAt: Date) {
            key = markerKey
            self.generation = generation.uuidString
            self.domainRaw = domainRaw
            self.entityID = entityID
            self.modifiedAt = modifiedAt
        }

        var markerIdentifier: String { key }
    }

    @Model
    final class StoredSyncAccountRecord {
        @Attribute(.unique) var stableID: String
        var generation: String
        var serverURL: String
        var username: String
        var deviceID: String
        var subscriptionCursor: Int
        var actionCursor: Int
        var subscriptionLastPulledAt: Date?
        var actionLastPulledAt: Date?
        var lastFullActionPull: Date?
        var lastSuccessfulSync: Date?
        var credentialKey: String?
        var serverKindRaw: String?
        var actionCursorSupported: Bool?
        var baselineComplete: Bool = false
        var needsFullRepair: Bool = false
        var nextExchangeDomainRaw: String = "subscriptions"

        init(
            generation: UUID,
            serverURL: String,
            username: String,
            deviceID: String,
            subscriptionCursor: Int = 0,
            actionCursor: Int = 0,
            subscriptionLastPulledAt: Date? = nil,
            actionLastPulledAt: Date? = nil,
            lastFullActionPull: Date? = nil,
            lastSuccessfulSync: Date? = nil
        ) {
            stableID = "gpodder"
            self.generation = generation.uuidString
            self.serverURL = serverURL
            self.username = username
            self.deviceID = deviceID
            self.subscriptionCursor = subscriptionCursor
            self.actionCursor = actionCursor
            self.subscriptionLastPulledAt = subscriptionLastPulledAt
            self.actionLastPulledAt = actionLastPulledAt
            self.lastFullActionPull = lastFullActionPull
            self.lastSuccessfulSync = lastSuccessfulSync
        }
    }

    @Model final class StoredSyncDomainRecord {
        @Attribute(.unique) var key: String = ""
        var generation: String = ""
        var domainRaw: String = ""
        var lastSuccessfulAt: Date?
        var failureCount: Int = 0
        var retryAt: Date?
        var errorCode: String?
        var errorMessage: String?
        init() {}
    }
    @Model final class StoredSyncSubscriptionRecord {
        @Attribute(.unique) var key: String = ""
        var generation: String = ""
        var feedID: String = ""
        var serverSubscribed: Bool?
        init() {}
    }
    @Model final class StoredURLAliasRecord {
        @Attribute(.unique) var stableID: String = ""
        var kindRaw: String = ""
        var normalizedURL: String = ""
        var feedID: String?
        var targetID: String = ""
        init() {}
    }
    @Model final class StoredRemoteActionRecord {
        @Attribute(.unique) var key: String = ""
        var generation: String = ""
        var podcastURL: String = ""
        var enclosureURL: String = ""
        var guid: String?
        var device: String?
        var eventTime: Date?
        var responseServerTime: Date?
        var encodedAction: Data = Data()
        var waitingReason: String = ""
        init() {}
    }
    @Model final class StoredRemoteActionHeadRecord {
        @Attribute(.unique) var key: String = ""
        var generation: String = ""
        var episodeID: String = ""
        var eventTime: Date?
        var fingerprint: String = ""
        var encodedAction: Data = Data()
        init() {}
    }
    @Model final class StoredSyncBatchRecord {
        @Attribute(.unique) var key: String = ""
        var generation: String = ""
        var domainRaw: String = ""
        var capturedAt: Date = Date()
        var eventIDsAndRevisions: Data = Data()
        var body: Data = Data()
        var stateRaw: String = "captured"
        init() {}
    }
    @Model final class StoredEpisodeNotificationRecord {
        @Attribute(.unique) var key: String = ""
        var feedID: String = ""
        var discoveredAt: Date = Date()
        var deliveryStateRaw: String = "pending"
        init() {}
    }
}
