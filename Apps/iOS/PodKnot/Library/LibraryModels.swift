import Foundation
import PodKnotCore
import SwiftData

struct StoredPodcast: Equatable {
    let feedID: FeedID
    let requestedURL: URL
    let effectiveURL: URL
    let title: String
    let author: String?
    let description: String?
    let artworkURL: URL?
}

struct StoredEpisode: Equatable {
    let id: EpisodeID
    let title: String
    let author: String?
    let description: String?
    let enclosureURL: URL
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let progress: TimeInterval
    let download: DownloadMetadata?
    let chapters: [Chapter]
}

struct DownloadMetadata: Equatable {
    let relativePath: String
    let byteCount: Int64
}

struct LibrarySnapshot: Equatable {
    let podcasts: [StoredPodcast]
    let episodes: [StoredEpisode]
    let current: EpisodeID?
    let position: TimeInterval
    let queue: [EpisodeID]
    let downloads: [EpisodeID: DownloadMetadata]
    let rate: Double
    let sleepDeadline: Date?
    let sleepEndEpisode: EpisodeID?

    static let empty = LibrarySnapshot(
        podcasts: [],
        episodes: [],
        current: nil,
        position: 0,
        queue: [],
        downloads: [:],
        rate: 1,
        sleepDeadline: nil,
        sleepEndEpisode: nil
    )
}

enum FollowOutcome: Equatable {
    case followed(FeedID)
    case alreadyFollowing(FeedID)
}

enum LibrarySyncMutation: Equatable, Sendable {
    case subscription(url: URL, isSubscribed: Bool)
    case episode(GPodderEpisodeAction)
}

enum LibraryStoreError: Error, Equatable {
    case invalidFeedURL
    case unknownEpisode(EpisodeID)
    case invalidDownloadPath
    case invalidByteCount
    case durationUnavailable
    case saveFailed
}

enum SchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self,
        StoredEpisodeRecord.self,
        StoredPlaybackRecord.self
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
