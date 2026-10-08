import Foundation
import SwiftData

// The podcast record gains `podcastGUID`; other records keep their V6/V7 types. `notificationsEnabled` stays,
// unused except for the one-time move of notification choices into settings.
enum SchemaV8: VersionedSchema {
    static let versionIdentifier = Schema.Version(8, 0, 0)
    static let models: [any PersistentModel.Type] = [
        StoredPodcastRecord.self, SchemaV6.StoredEpisodeRecord.self, SchemaV7.StoredPlaybackRecord.self,
        SchemaV6.StoredSyncMarkerRecord.self, SchemaV6.StoredSyncAccountRecord.self,
        SchemaV6.StoredSyncDomainRecord.self, SchemaV6.StoredSyncSubscriptionRecord.self,
        SchemaV6.StoredURLAliasRecord.self, SchemaV6.StoredRemoteActionRecord.self,
        SchemaV6.StoredRemoteActionHeadRecord.self, SchemaV6.StoredSyncBatchRecord.self,
        SchemaV6.StoredEpisodeNotificationRecord.self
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
        /// The podcast's identity across devices (`PodcastGUID`): the feed's `<podcast:guid>` or the one derived
        /// from its URL. Written on follow and on each refreshed feed; nil until then for podcasts from older versions.
        var podcastGUID: String?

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
