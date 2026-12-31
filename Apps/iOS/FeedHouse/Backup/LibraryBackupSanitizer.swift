import Foundation
import FeedHouseCore
import SwiftData

/// What leaves the device in a backup. Library data does (subscriptions, episodes, listening state and history,
/// the queue and the current episode). Anything describing this device doesn't:
/// - downloads: the audio stays on this iPhone, so the paths would point at nothing elsewhere
/// - the gPodder account and its sync bookkeeping, since the device ID and keychain credentials belong here
/// - notification delivery records, since alerts already shown here aren't another device's
/// - the sleep timer and per-device feed retry backoff
/// - the account token in a FeedHouse proxy's addresses: feeds go back to the publisher's, and what the proxy made
///   (transcripts, chapters, segments) comes again from its updates once the account is connected
///
/// Uses the current schema's record types; update them together with `LibraryDatabase` on a schema change.
enum LibraryBackupSanitizer {
    private typealias PodcastRecord = SchemaV15.StoredPodcastRecord
    private typealias EpisodeRecord = SchemaV14.StoredEpisodeRecord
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
        for alias in try context.fetch(FetchDescriptor<SchemaV6.StoredURLAliasRecord>())
        where carriesToken(alias.normalizedURL) {
            context.delete(alias)
        }
        for episode in try context.fetch(FetchDescriptor<EpisodeRecord>()) { removeToken(from: episode) }
        for podcast in try context.fetch(FetchDescriptor<PodcastRecord>()) {
            if carriesToken(podcast.requestedURL) || carriesToken(podcast.effectiveURL) {
                // Without a stored guid the identity would follow the address.
                if podcast.podcastGUID == nil, let address = URL(string: podcast.effectiveURL) {
                    podcast.podcastGUID = PodcastGUID.derived(from: address)
                }
                podcast.requestedURL = tokenless(podcast.requestedURL)
                podcast.effectiveURL = tokenless(podcast.effectiveURL)
                podcast.etag = nil
                podcast.lastModified = nil
            }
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

    private static func carriesToken(_ address: String?) -> Bool {
        address.flatMap(URL.init(string:)).map(ProxiedFeedURL.carriesToken) ?? false
    }

    /// The address behind a proxied one, or the proxied one cut before its token when that can't be read.
    private static func tokenless(_ address: String) -> String {
        guard let url = URL(string: address), ProxiedFeedURL.carriesToken(url) else { return address }
        let original = ProxiedFeedURL.original(of: url) ?? ProxiedFeedURL.originalAudio(of: url)
        return original?.absoluteString ?? String(address[..<(address.range(of: "/u/")?.lowerBound ?? address.endIndex)])
    }

    private static func removeToken(from episode: EpisodeRecord) {
        if carriesToken(episode.enclosureURL) { episode.enclosureURL = tokenless(episode.enclosureURL) }
        if carriesToken(episode.artworkURL) { episode.artworkURL = nil }
        let links = episode.transcriptsData.flatMap { try? JSONDecoder().decode([TranscriptLink].self, from: $0) } ?? []
        let isTranscribed = links.contains { ProxiedFeedURL.carriesToken($0.url) }
        guard isTranscribed || carriesToken(episode.chaptersURL) || carriesToken(episode.segmentsURL) else { return }
        if isTranscribed { episode.transcriptsData = nil }
        if carriesToken(episode.chaptersURL) { episode.chaptersURL = nil }
        if carriesToken(episode.segmentsURL) { episode.segmentsURL = nil }
        episode.fileTimelineSize = nil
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
        let schema = Schema(versionedSchema: SchemaV15.self)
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
