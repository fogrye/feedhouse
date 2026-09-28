import Foundation
import SwiftData

// Unchanged records retain their V6 model types; only the playback session gains pausedAt.
enum SchemaV7: VersionedSchema {
    static let versionIdentifier = Schema.Version(7, 0, 0)
    static let models: [any PersistentModel.Type] = [
        SchemaV6.StoredPodcastRecord.self, SchemaV6.StoredEpisodeRecord.self, StoredPlaybackRecord.self,
        SchemaV6.StoredSyncMarkerRecord.self, SchemaV6.StoredSyncAccountRecord.self,
        SchemaV6.StoredSyncDomainRecord.self, SchemaV6.StoredSyncSubscriptionRecord.self,
        SchemaV6.StoredURLAliasRecord.self, SchemaV6.StoredRemoteActionRecord.self,
        SchemaV6.StoredRemoteActionHeadRecord.self, SchemaV6.StoredSyncBatchRecord.self,
        SchemaV6.StoredEpisodeNotificationRecord.self
    ]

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
        var pausedAt: Date?

        init() {
            stableID = "playback"
            position = 0
            rate = 1
        }
    }
}
