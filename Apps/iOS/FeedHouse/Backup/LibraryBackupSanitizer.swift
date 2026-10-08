import Foundation
import FeedHouseCore
import SwiftData

/// What leaves the device in a backup. Library data does (subscriptions, episodes, listening state and history,
/// the queue and the current episode). Anything describing this device doesn't:
/// - downloads: the audio stays on this iPhone, so the paths would point at nothing elsewhere
/// - the gPodder account and its sync bookkeeping, since the device ID and keychain credentials belong here
/// - notification delivery records, since alerts already shown here aren't another device's
/// - the sleep timer and per-device feed retry backoff
///
/// Uses the current schema's record types; update them together with `LibraryDatabase` on a schema change.
enum LibraryBackupSanitizer {
    private typealias PodcastRecord = SchemaV8.StoredPodcastRecord
    private typealias EpisodeRecord = SchemaV10.StoredEpisodeRecord
    private typealias PlaybackRecord = SchemaV7.StoredPlaybackRecord

    struct Download: Sendable {
        let relativePath: String
        let byteCount: Int64
    }

    /// Removes device-only data from a standalone copy of the store.
    static func sanitize(storeAt url: URL) throws {
        let context = try context(forStoreAt: url)
        try delete(SchemaV6.StoredSyncAccountRecord.self, in: context)
        try delete(SchemaV6.StoredSyncMarkerRecord.self, in: context)
        try delete(SchemaV6.StoredSyncBatchRecord.self, in: context)
        try delete(SchemaV6.StoredRemoteActionRecord.self, in: context)
        try delete(SchemaV6.StoredRemoteActionHeadRecord.self, in: context)
        try delete(SchemaV6.StoredSyncSubscriptionRecord.self, in: context)
        try delete(SchemaV6.StoredSyncDomainRecord.self, in: context)
        try delete(SchemaV6.StoredEpisodeNotificationRecord.self, in: context)
        for episode in try context.fetch(FetchDescriptor<EpisodeRecord>()) where episode.downloadRelativePath != nil {
            episode.downloadRelativePath = nil
            episode.downloadByteCount = nil
        }
        for podcast in try context.fetch(FetchDescriptor<PodcastRecord>()) {
            podcast.nextFeedAttemptAt = nil
            podcast.lastFeedAttemptAt = nil
            podcast.feedFailureCount = 0
            podcast.retryAfter = nil
        }
        for playback in try context.fetch(FetchDescriptor<PlaybackRecord>()) {
            playback.sleepDeadline = nil
            playback.sleepEndEpisodeKey = nil
        }
        try context.save()
    }

    /// This device's downloads recorded in a store, so a restore can keep them.
    static func downloads(inStoreAt url: URL) throws -> [EpisodeID: Download] {
        let context = try context(forStoreAt: url)
        var downloads: [EpisodeID: Download] = [:]
        for episode in try context.fetch(FetchDescriptor<EpisodeRecord>()) {
            guard let path = episode.downloadRelativePath else { continue }
            let id = EpisodeID(feedID: FeedID(rawValue: episode.feedID), guid: episode.guid)
            downloads[id] = Download(relativePath: path, byteCount: episode.downloadByteCount ?? 0)
        }
        return downloads
    }

    private static func context(forStoreAt url: URL) throws -> ModelContext {
        let schema = Schema(versionedSchema: SchemaV10.self)
        let configuration = ModelConfiguration("Backup", schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(
            for: schema, migrationPlan: FeedHouseMigrationPlan.self, configurations: [configuration]
        )
        let context = ModelContext(container)
        context.autosaveEnabled = false
        return context
    }

    private static func delete<Model: PersistentModel>(_: Model.Type, in context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<Model>()) { context.delete(row) }
    }
}
