import FeedHouseCore
import Foundation
import SwiftData

// Historical model declarations are frozen: migration versions must keep their original shape.
enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [
        SchemaV3.StoredPodcastRecord.self,
        SchemaV2.StoredEpisodeRecord.self,
        StoredPlaybackRecord.self
    ]
}

enum SchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static let models: [any PersistentModel.Type] = [
        SchemaV3.StoredPodcastRecord.self,
        StoredEpisodeRecord.self,
        StoredPlaybackRecord.self,
        StoredSyncAccountRecord.self,
        StoredSyncMarkerRecord.self,
        StoredPodcastActionCursorRecord.self
    ]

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
}

enum SchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self,
        StoredEpisodeRecord.self,
        StoredPlaybackRecord.self,
        StoredSyncAccountRecord.self,
        StoredSyncMarkerRecord.self,
        StoredPodcastActionCursorRecord.self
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
        var followedOrder: Int
        var isSubscribed: Bool
        var etag: String?
        var lastModified: String?
        var cacheExpiration: Date?
        var retryAfter: Date?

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
}

enum SchemaV4: VersionedSchema {
    static let versionIdentifier = Schema.Version(4, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self,
        StoredEpisodeRecord.self,
        StoredPlaybackRecord.self,
        StoredSyncAccountRecord.self,
        StoredSyncMarkerRecord.self,
        StoredPodcastActionCursorRecord.self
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
        var copyright: String?
        var followedOrder: Int
        var isSubscribed: Bool
        var etag: String?
        var lastModified: String?
        var cacheExpiration: Date?
        var retryAfter: Date?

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
}

enum SchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self,
        StoredEpisodeRecord.self,
        StoredPlaybackRecord.self,
        StoredSyncAccountRecord.self,
        StoredSyncMarkerRecord.self,
        StoredPodcastActionCursorRecord.self
    ]
}

enum FeedHouseMigrationPlan: SchemaMigrationPlan {
    static let schemas: [any VersionedSchema.Type] = [
        SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self,
        SchemaV7.self, SchemaV8.self, SchemaV9.self, SchemaV10.self, SchemaV11.self, SchemaV12.self,
        SchemaV13.self, SchemaV14.self, SchemaV15.self
    ]
    /// Runs once, on the upgrade to V15: a proxied feed stored before the provider marker would answer 304 and
    /// never bring it.
    @Sendable private static func dropProxiedValidators(_ context: ModelContext) throws {
        // swiftlint:disable:next library_fetch
        let podcasts = try context.fetch(FetchDescriptor<SchemaV15.StoredPodcastRecord>())
        for podcast in podcasts
        where URL(string: podcast.effectiveURL).flatMap(ProxiedFeedURL.original(of:)) != nil {
            podcast.etag = nil
            podcast.lastModified = nil
        }
        try context.save()
    }

    static let stages: [MigrationStage] = [
        .lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self),
        .lightweight(fromVersion: SchemaV2.self, toVersion: SchemaV3.self),
        .lightweight(fromVersion: SchemaV3.self, toVersion: SchemaV4.self),
        .lightweight(fromVersion: SchemaV4.self, toVersion: SchemaV5.self),
        .lightweight(fromVersion: SchemaV5.self, toVersion: SchemaV6.self),
        .lightweight(fromVersion: SchemaV6.self, toVersion: SchemaV7.self),
        .lightweight(fromVersion: SchemaV7.self, toVersion: SchemaV8.self),
        .lightweight(fromVersion: SchemaV8.self, toVersion: SchemaV9.self),
        .lightweight(fromVersion: SchemaV9.self, toVersion: SchemaV10.self),
        .lightweight(fromVersion: SchemaV10.self, toVersion: SchemaV11.self),
        .lightweight(fromVersion: SchemaV11.self, toVersion: SchemaV12.self),
        .lightweight(fromVersion: SchemaV12.self, toVersion: SchemaV13.self),
        .lightweight(fromVersion: SchemaV13.self, toVersion: SchemaV14.self),
        .custom(
            fromVersion: SchemaV14.self, toVersion: SchemaV15.self, willMigrate: nil,
            didMigrate: dropProxiedValidators
        )
    ]
}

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

@Model
final class StoredPodcastActionCursorRecord {
    @Attribute(.unique) var key: String
    var generation: String
    var feedID: String
    var cursor: Int
    var lastPulledAt: Date?

    init(cursorKey: String, generation: UUID, feedID: String, cursor: Int, lastPulledAt: Date?) {
        key = cursorKey
        self.generation = generation.uuidString
        self.feedID = feedID
        self.cursor = cursor
        self.lastPulledAt = lastPulledAt
    }
}
