import Foundation
import SwiftData

// The episode record gains the length of the file a FeedHouse proxy timed its artifacts on; other records keep their
// earlier types.
enum SchemaV14: VersionedSchema {
    static let versionIdentifier = Schema.Version(14, 0, 0)
    static let models: [any PersistentModel.Type] = [
        SchemaV8.StoredPodcastRecord.self, StoredEpisodeRecord.self, SchemaV7.StoredPlaybackRecord.self,
        SchemaV6.StoredSyncMarkerRecord.self, SchemaV6.StoredSyncAccountRecord.self,
        SchemaV6.StoredSyncDomainRecord.self, SchemaV6.StoredSyncSubscriptionRecord.self,
        SchemaV6.StoredURLAliasRecord.self, SchemaV6.StoredRemoteActionRecord.self,
        SchemaV6.StoredRemoteActionHeadRecord.self, SchemaV6.StoredSyncBatchRecord.self,
        SchemaV6.StoredEpisodeNotificationRecord.self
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
        /// Encoded `[TranscriptLink]` from the item's `<podcast:transcript>` elements.
        var transcriptsData: Data?
        /// The channel's `<language>`, copied onto each episode so transcription needs no podcast lookup.
        var language: String?
        /// Encoded `[Chapter]` made on the device from the episode's transcript: nil until one was made, `[]` when
        /// the transcript gave none. Feed refreshes never write it, and the feed's own chapters take precedence.
        var generatedChaptersData: Data?
        /// How `generatedChaptersData` was made (`ChapterOrigin`), so chapters a cloud model would improve are made
        /// again once one is connected.
        var generatedChaptersOrigin: String?
        /// The item's `<itunes:episodeType>` (`EpisodeType` raw value); nil when the feed doesn't say.
        var episodeTypeRaw: String?
        /// The item's `<feedhouse:segments url>`: where its published sections are fetched; nil when the feed has none.
        var segmentsURL: String?
        /// The item's `<podcast:chapters url>`: a JSON chapters file used when the feed has no inline chapters; nil when absent.
        var chaptersURL: String?
        /// Set by a FeedHouse proxy's updates when the times of the episode's chapters, segments and transcript are
        /// positions in a file of exactly this many bytes. nil: the times follow the ad-free timeline (Megaphone),
        /// or the proxy never said. 0: a timeline the app can't check, which no audio matches.
        var fileTimelineSize: Int64?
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
