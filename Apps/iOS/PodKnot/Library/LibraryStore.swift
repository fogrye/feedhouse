import Foundation
import Observation
import PodKnotCore
import SwiftData

@MainActor
@Observable
final class LibraryStore {
    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let saveHook: (() throws -> Void)?

    private(set) var snapshot: LibrarySnapshot

    init(
        storeURL: URL? = nil,
        inMemory: Bool = false,
        saveHook: (() throws -> Void)? = nil
    ) throws {
        let schema = Schema(versionedSchema: SchemaV1.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(
                "Library",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
        } else {
            let storeURL = try storeURL ?? FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                .appendingPathComponent("Library.store")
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

        container = try ModelContainer(for: schema, migrationPlan: nil, configurations: [configuration])
        context = ModelContext(container)
        self.saveHook = saveHook
        context.autosaveEnabled = false
        snapshot = try Self.makeSnapshot(context)
    }

    func podcast(feedID: FeedID) -> StoredPodcast? {
        snapshot.podcasts.first { $0.feedID == feedID }
    }

    func episode(id: EpisodeID) -> StoredEpisode? {
        snapshot.episodes.first { $0.id == id }
    }

    func follow(_ podcast: Podcast) throws -> FollowOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }

        let aliases = Set([requestedURL.absoluteString, effectiveURL.absoluteString])
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let record: StoredPodcastRecord
        let outcome: FollowOutcome

        if let existing = podcasts.first(where: {
            aliases.contains($0.requestedURL) || aliases.contains($0.effectiveURL)
        }) {
            record = existing
            if existing.isSubscribed {
                outcome = .alreadyFollowing(FeedID(rawValue: existing.feedID))
            } else {
                existing.isSubscribed = true
                outcome = .followed(FeedID(rawValue: existing.feedID))
            }
        } else {
            let nextOrder = (podcasts.map(\.followedOrder).max() ?? -1) + 1
            record = StoredPodcastRecord(
                feedID: UUID().uuidString.lowercased(),
                requestedURL: requestedURL.absoluteString,
                effectiveURL: effectiveURL.absoluteString,
                title: podcast.title,
                author: podcast.author,
                podcastDescription: podcast.description,
                artworkURL: podcast.artworkURL?.absoluteString,
                followedOrder: nextOrder,
                isSubscribed: true
            )
            context.insert(record)
            outcome = .followed(FeedID(rawValue: record.feedID))
        }

        record.title = podcast.title
        record.author = podcast.author
        record.podcastDescription = podcast.description
        record.artworkURL = podcast.artworkURL?.absoluteString
        try upsert(podcast.episodes, feedID: record.feedID)
        try saveAndPublish()
        return outcome
    }

    func unfollow(feedID: FeedID) throws {
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == feedID.rawValue
        }) else {
            return
        }

        record.isSubscribed = false
        try saveAndPublish()
    }

    func setQueue(_ episodeIDs: [EpisodeID]) throws {
        try setPlaybackState(
            current: snapshot.current,
            position: snapshot.position,
            queue: episodeIDs,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }

    func setPlayback(current episodeID: EpisodeID?, position: TimeInterval) throws {
        try setPlaybackState(
            current: episodeID,
            position: position,
            queue: snapshot.queue,
            rate: snapshot.rate,
            sleepDeadline: snapshot.sleepDeadline,
            sleepEndEpisode: snapshot.sleepEndEpisode
        )
    }

    func setPlaybackState(
        current episodeID: EpisodeID?,
        position: TimeInterval,
        queue episodeIDs: [EpisodeID],
        rate: Double,
        sleepDeadline: Date?,
        sleepEndEpisode: EpisodeID?
    ) throws {
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let currentKey = episodeID.map(Self.episodeIDString)
        let currentRecord = currentKey.flatMap { recordsByID[$0] }
        if episodeID != nil, currentRecord == nil {
            throw LibraryStoreError.unknownEpisode(episodeID!)
        }
        if let sleepEndEpisode,
           recordsByID[Self.episodeIDString(sleepEndEpisode)] == nil {
            throw LibraryStoreError.unknownEpisode(sleepEndEpisode)
        }

        let queue = QueueState(current: episodeID, upcoming: episodeIDs).upcoming
        for episodeID in queue where recordsByID[Self.episodeIDString(episodeID)] == nil {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        for record in records {
            record.queuePosition = queue.firstIndex {
                Self.episodeIDString($0) == record.stableID
            }
        }

        let playbacks = try context.fetch(FetchDescriptor<StoredPlaybackRecord>())
        let playback = playbacks.first ?? StoredPlaybackRecord()
        if playbacks.isEmpty {
            context.insert(playback)
        }

        let normalized = currentRecord.map {
            ProgressRules.clampedPosition(position, duration: $0.duration)
        } ?? 0
        playback.currentEpisodeKey = currentKey
        playback.position = normalized
        playback.rate = rate.isFinite && rate > 0 ? rate : 1
        playback.sleepDeadline = sleepDeadline
        playback.sleepEndEpisodeKey = sleepEndEpisode.map(Self.episodeIDString)
        currentRecord?.progress = normalized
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

        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        guard let record = records.first(where: { $0.stableID == Self.episodeIDString(episodeID) }) else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        record.downloadRelativePath = metadata?.relativePath
        record.downloadByteCount = metadata?.byteCount
        try saveAndPublish()
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) throws {
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        guard let record = records.first(where: { $0.stableID == Self.episodeIDString(episodeID) }) else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        record.progress = isPlayed ? record.duration ?? 0 : 0
        try saveAndPublish()
    }

    private func upsert(_ episodes: [Episode], feedID: String) throws {
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let existing = Dictionary(uniqueKeysWithValues: records.map { ($0.stableID, $0) })
        let chapterEncoder = JSONEncoder()

        for (sourceOrder, episode) in episodes.enumerated() {
            let episodeID = EpisodeID(feedID: FeedID(rawValue: feedID), guid: episode.guid)
            let stableID = Self.episodeIDString(episodeID)
            let record = existing[stableID] ?? StoredEpisodeRecord()
            if existing[stableID] == nil {
                context.insert(record)
            }

            record.stableID = stableID
            record.feedID = feedID
            record.guid = episode.guid
            record.title = episode.title
            record.author = episode.author
            record.episodeDescription = episode.description
            record.enclosureURL = episode.enclosureURL.absoluteString
            record.publicationDate = episode.publicationDate
            record.duration = episode.duration
            record.artworkURL = episode.artworkURL?.absoluteString
            record.sourceOrder = sourceOrder
            record.chaptersData = try chapterEncoder.encode(episode.chapters)
        }
    }

    private func saveAndPublish() throws {
        do {
            try saveHook?()
            try context.save()
            snapshot = try Self.makeSnapshot(context)
        } catch {
            context.rollback()
            snapshot = (try? Self.makeSnapshot(context)) ?? snapshot
            throw LibraryStoreError.saveFailed
        }
    }

    private static func episodeIDString(_ episodeID: EpisodeID) -> String {
        "\(episodeID.feedID.rawValue.count):\(episodeID.feedID.rawValue)\(episodeID.guid)"
    }

    private static func isRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }

    private static func makeSnapshot(_ context: ModelContext) throws -> LibrarySnapshot {
        let podcastRecords = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).filter(\.isSubscribed)
        let episodeRecords = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let playback = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first

        let podcasts = podcastRecords
            .sorted { ($0.followedOrder, $0.feedID) < ($1.followedOrder, $1.feedID) }
            .map {
                StoredPodcast(
                    feedID: FeedID(rawValue: $0.feedID),
                    requestedURL: URL(string: $0.requestedURL)!,
                    effectiveURL: URL(string: $0.effectiveURL)!,
                    title: $0.title,
                    author: $0.author,
                    description: $0.podcastDescription,
                    artworkURL: $0.artworkURL.flatMap(URL.init(string:))
                )
            }

        let orderedRecords = episodeRecords.sorted {
            ($0.feedID, $0.sourceOrder, $0.guid) < ($1.feedID, $1.sourceOrder, $1.guid)
        }
        let chapterDecoder = JSONDecoder()
        let episodes = orderedRecords.map { record in
            let episodeID = EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid)
            let download = record.downloadRelativePath.flatMap { path in
                record.downloadByteCount.map { DownloadMetadata(relativePath: path, byteCount: $0) }
            }
            let chapters = record.chaptersData.flatMap { try? chapterDecoder.decode([Chapter].self, from: $0) } ?? []
            return StoredEpisode(
                id: episodeID,
                title: record.title,
                author: record.author,
                description: record.episodeDescription,
                enclosureURL: URL(string: record.enclosureURL)!,
                publicationDate: record.publicationDate,
                duration: record.duration,
                artworkURL: record.artworkURL.flatMap(URL.init(string:)),
                progress: record.progress,
                download: download,
                chapters: chapters
            )
        }
        let episodeIDs = Dictionary(uniqueKeysWithValues: episodeRecords.map {
            ($0.stableID, EpisodeID(feedID: FeedID(rawValue: $0.feedID), guid: $0.guid))
        })
        let queue = episodeRecords
            .compactMap { record in record.queuePosition.map { ($0, record.stableID) } }
            .sorted { $0.0 < $1.0 }
            .compactMap { episodeIDs[$0.1] }
        let downloads = Dictionary(uniqueKeysWithValues: episodes.compactMap { episode in
            episode.download.map { (episode.id, $0) }
        })

        return LibrarySnapshot(
            podcasts: podcasts,
            episodes: episodes,
            current: playback?.currentEpisodeKey.flatMap { episodeIDs[$0] },
            position: playback?.position ?? 0,
            queue: queue,
            downloads: downloads,
            rate: playback.map { $0.rate.isFinite && $0.rate > 0 ? $0.rate : 1 } ?? 1,
            sleepDeadline: playback?.sleepDeadline,
            sleepEndEpisode: playback?.sleepEndEpisodeKey.flatMap { episodeIDs[$0] }
        )
    }
}
