import Foundation
import PodKnotCore
import SwiftData

struct StoredPodcast: Equatable, Sendable {
    let feedID: FeedID
    let requestedURL: URL
    let effectiveURL: URL
    let title: String
    let author: String?
    let description: String?
    let artworkURL: URL?
    let websiteURL: URL?
    let categories: [PodcastCategory]
    let copyright: String?
    let notificationsEnabled: Bool
    let lastFeedCheckedAt: Date?
    let nextFeedAttemptAt: Date?
    init(
        feedID: FeedID, requestedURL: URL, effectiveURL: URL, title: String,
        author: String?, description: String?, artworkURL: URL?, websiteURL: URL?,
        categories: [PodcastCategory], copyright: String?,
        notificationsEnabled: Bool = false, lastFeedCheckedAt: Date? = nil,
        nextFeedAttemptAt: Date? = nil
    ) {
        self.feedID = feedID
        self.requestedURL = requestedURL
        self.effectiveURL = effectiveURL
        self.title = title
        self.author = author
        self.description = description
        self.artworkURL = artworkURL
        self.websiteURL = websiteURL
        self.categories = categories
        self.copyright = copyright
        self.notificationsEnabled = notificationsEnabled
        self.lastFeedCheckedAt = lastFeedCheckedAt
        self.nextFeedAttemptAt = nextFeedAttemptAt
    }
}

struct StoredEpisode: Equatable, Sendable {
    let id: EpisodeID
    let title: String
    let author: String?
    let description: String?
    let enclosureURL: URL
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let progress: TimeInterval
    let listening: ListeningState
    let controlRevision: Int64
    let lastListenedAt: Date?
    private let chapterStorage: StoredEpisodeChapterStorage
    let download: DownloadMetadata?
    var isPlayed: Bool { listening.isPlayed }
    var isListened: Bool { listening.isPlayed || listening.furthestPosition > 0 }

    var chapters: [Chapter] {
        chapterStorage.chapters
    }

    init(
        id: EpisodeID,
        title: String,
        author: String?,
        description: String?,
        enclosureURL: URL,
        publicationDate: Date?,
        duration: TimeInterval?,
        artworkURL: URL?,
        progress: TimeInterval,
        listening: ListeningState,
        controlRevision: Int64,
        lastListenedAt: Date?,
        download: DownloadMetadata?,
        chaptersData: Data?
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.description = description
        self.enclosureURL = enclosureURL
        self.publicationDate = publicationDate
        self.duration = duration
        self.artworkURL = artworkURL
        self.listening = listening
        self.controlRevision = controlRevision
        self.progress = progress
        self.lastListenedAt = lastListenedAt
        self.download = download
        chapterStorage = StoredEpisodeChapterStorage(data: chaptersData)
    }
}

private final class StoredEpisodeChapterStorage: @unchecked Sendable, Equatable {
    private let data: Data?
    private let lock = NSLock()
    private var cachedChapters: [Chapter]?

    init(data: Data?) {
        self.data = data
    }

    var chapters: [Chapter] {
        lock.withLock {
            if let cachedChapters {
                return cachedChapters
            }
            let decoded = data.flatMap { try? JSONDecoder().decode([Chapter].self, from: $0) } ?? []
            cachedChapters = decoded
            return decoded
        }
    }

    static func == (lhs: StoredEpisodeChapterStorage, rhs: StoredEpisodeChapterStorage) -> Bool {
        lhs === rhs || lhs.data == rhs.data
    }
}

enum RecentEpisodeRules {
    static func newestFirst(_ episodes: [StoredEpisode]) -> [(offset: Int, element: StoredEpisode)] {
        episodes.enumerated().sorted { lhs, rhs in
            let leftDate = lhs.element.publicationDate ?? .distantPast
            let rightDate = rhs.element.publicationDate ?? .distantPast
            return leftDate == rightDate ? lhs.offset < rhs.offset : leftDate > rightDate
        }
    }

    static func isListened(_ episode: StoredEpisode) -> Bool {
        episode.isListened
    }

    static func newEpisodes(_ episodes: [StoredEpisode], excluding current: EpisodeID?) -> [StoredEpisode] {
        let listenedFeeds = Set(episodes.lazy.filter(isListened).map(\.id.feedID))
        var reachedListened = Set<FeedID>()
        return newestFirst(episodes).compactMap { _, episode in
            guard listenedFeeds.contains(episode.id.feedID),
                  !reachedListened.contains(episode.id.feedID) else { return nil }
            if isListened(episode) {
                reachedListened.insert(episode.id.feedID)
                return nil
            }
            return episode.id == current ? nil : episode
        }
    }
}

struct DownloadMetadata: Equatable, Sendable {
    let relativePath: String
    let byteCount: Int64
}

struct LibrarySnapshot: Equatable, Sendable {
    let podcasts: [StoredPodcast]
    let episodes: [StoredEpisode]
    let current: EpisodeID?
    let position: TimeInterval
    let queue: [EpisodeID]
    let downloads: [EpisodeID: DownloadMetadata]
    let rate: Double
    let sleepDeadline: Date?
    let sleepEndEpisode: EpisodeID?
    let sessionRevision: Int64
    let didReachEnd: Bool

    static let empty = LibrarySnapshot(
        podcasts: [],
        episodes: [],
        current: nil,
        position: 0,
        queue: [],
        downloads: [:],
        rate: 1,
        sleepDeadline: nil,
        sleepEndEpisode: nil,
        sessionRevision: 0,
        didReachEnd: false
    )
}


struct LibraryListProjection: Equatable, Sendable {
    let podcasts: [StoredPodcast]
    let latestEpisodeByFeed: [FeedID: EpisodeID]
    let recentUnplayedCountByFeed: [FeedID: Int]
}

enum FollowOutcome: Equatable, Sendable {
    case followed(FeedID)
    case alreadyFollowing(FeedID)
}

struct LibrarySyncRequest: Sendable {
    let domain: GPodderSyncDomain
    let urgency: GPodderSyncUrgency
}

struct LibraryDatabaseResult<Value: Sendable>: Sendable {
    let value: Value
    let snapshot: LibrarySnapshot?
    let libraryList: LibraryListProjection?
    let syncRequests: [LibrarySyncRequest]
    let listeningChanges: [EpisodeListeningChange]
}

enum GPodderSyncDomain: String, Codable, Sendable {
    case subscriptions = "subscription"
    case playback
}

enum GPodderSyncUrgency: Equatable, Sendable {
    case immediate
    case deferred
}


struct SyncAccountSnapshot: Equatable, Sendable {
    let generation: UUID
    let serverURL: URL
    let username: String
    let deviceID: String
    let subscriptionCursor: Int
    let actionCursor: Int
    let subscriptionLastPulledAt: Date?
    let actionLastPulledAt: Date?
    let lastFullActionPull: Date?
    let lastSuccessfulSync: Date?
    let credentialKey: String?
    let serverKindRaw: String?
    let actionCursorSupported: Bool?
    let baselineComplete: Bool
    let needsFullRepair: Bool
    let nextExchangeDomainRaw: String
}


struct FeedRefreshCandidate: Sendable {
    let feedID: FeedID
    let url: URL
    let validators: FeedRequestValidators
}

enum LibraryStoreError: Error, Equatable {
    case invalidFeedURL
    case unknownEpisode(EpisodeID)
    case invalidDownloadPath
    case invalidByteCount
    case durationUnavailable
    case syncAccountUnavailable
    case saveFailed
}

struct SyncOutboxEvent: Codable, Sendable {
    let version: Int
    let subscribedURL: String?
    let isSubscribed: Bool?
    let action: GPodderEpisodeAction?
}

struct PlaybackSessionMetadata: Equatable, Sendable {
    let queue: [EpisodeID]
    let rate: Double
    let sleepDeadline: Date?
    let sleepEndEpisode: EpisodeID?
}

struct PlaybackSessionToken: Equatable, Sendable {
    let episodeID: EpisodeID
    let sessionRevision: Int64
    let controlRevision: Int64
    let passID: UUID
}
struct PlaybackSelection: Sendable {
    let token: PlaybackSessionToken
    let position: TimeInterval
    let didReachEnd: Bool
}

enum PlaybackCheckpointReason: Equatable, Sendable {
    case periodic, pause, background, switchEpisode, seek, ended
}

struct PlaybackCheckpoint: Sendable {
    let token: PlaybackSessionToken
    let position: TimeInterval
    let mediaDuration: TimeInterval?
    let occurredAt: Date
    let reason: PlaybackCheckpointReason
}

struct EpisodeListeningChange: Sendable {
    enum Origin: Sendable { case checkpoint, localExplicit, remote }
    let episodeID: EpisodeID
    let origin: Origin
    let oldControlRevision: Int64
    let newControlRevision: Int64
    let oldState: ListeningState
    let newState: ListeningState
}

struct SyncDomainStatus: Sendable {
    let domain: GPodderSyncDomain
    let lastSuccessfulAt: Date?
    let failureCount: Int
    let retryAt: Date?
    let errorCode: String?
    let errorMessage: String?
    let pendingCount: Int
    let blockedCount: Int
}

enum SyncBatchState: String, Sendable { case captured, uncertain }

struct SyncCapturedBatch: Sendable {
    let id: UUID
    let domain: GPodderSyncDomain
    let body: Data
    let state: SyncBatchState
}

enum FeedRefreshCommitOutcome: Sendable {
    case modified(Podcast, FeedResponseMetadata)
    case notModified(FeedResponseMetadata)
    case failed(Date?)
}

struct EpisodeNotificationCandidate: Sendable {
    let episodeID: EpisodeID
    let feedID: FeedID
    let title: String
    let podcastTitle: String
    let requestIdentifier: String
}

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

enum PodKnotMigrationPlan: SchemaMigrationPlan {
    static let schemas: [any VersionedSchema.Type] = [
        SchemaV1.self, SchemaV2.self, SchemaV3.self, SchemaV4.self, SchemaV5.self, SchemaV6.self
    ]
    static let stages: [MigrationStage] = [
        .lightweight(fromVersion: SchemaV1.self, toVersion: SchemaV2.self),
        .lightweight(fromVersion: SchemaV2.self, toVersion: SchemaV3.self),
        .lightweight(fromVersion: SchemaV3.self, toVersion: SchemaV4.self),
        .lightweight(fromVersion: SchemaV4.self, toVersion: SchemaV5.self),
        .lightweight(fromVersion: SchemaV5.self, toVersion: SchemaV6.self)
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

    var cursorIdentifier: String { key }
}
