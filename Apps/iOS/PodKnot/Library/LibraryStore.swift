import Foundation
import Observation
import PodKnotCore
import SwiftData

// swiftlint:disable file_length
@MainActor
@Observable
// swiftlint:disable:next type_body_length
final class LibraryStore {
    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let saveHook: (() throws -> Void)?

    private(set) var snapshot: LibrarySnapshot
    @ObservationIgnored var onRemotePlaybackPosition: (@MainActor (EpisodeID, TimeInterval) -> Void)?
    @ObservationIgnored var onSyncMutation: (@MainActor (LibrarySyncMutation) throws -> Void)?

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

    func podcast(url: URL) -> StoredPodcast? {
        guard let url = FeedURLNormalizer.normalize(url) else { return nil }
        return snapshot.podcasts.first { $0.requestedURL == url || $0.effectiveURL == url }
    }

    func episode(id: EpisodeID) -> StoredEpisode? {
        snapshot.episodes.first { $0.id == id }
    }

    func episode(podcastURL: URL, guid: String?, enclosureURL: URL?) -> StoredEpisode? {
        guard let feedID = podcast(url: podcastURL)?.feedID else { return nil }
        let episodes = snapshot.episodes.filter { $0.id.feedID == feedID }
        if let guid, !guid.isEmpty,
           let episode = episodes.first(where: { $0.id.guid == guid }) {
            return episode
        }
        return enclosureURL.flatMap { enclosureURL in
            episodes.first { $0.enclosureURL == enclosureURL }
        }
    }

    func follow(_ podcast: Podcast) throws -> FollowOutcome {
        try follow(podcast, emittingSyncMutation: true)
    }

    func applyRemoteFollow(_ podcast: Podcast) throws -> FollowOutcome {
        try follow(podcast, emittingSyncMutation: false)
    }

    func refreshFollowedPodcasts(
        fetch: (URL) async throws -> Podcast?
    ) async {
        for storedPodcast in snapshot.podcasts {
            guard !Task.isCancelled else { return }
            do {
                if let podcast = try await fetch(storedPodcast.requestedURL),
                   snapshot.podcasts.contains(where: { $0.feedID == storedPodcast.feedID }) {
                    _ = try applyRemoteFollow(podcast)
                }
            } catch is CancellationError {
                return
            } catch {
                continue
            }
        }
    }

    func unfollow(feedID: FeedID) throws {
        guard let record = try context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == feedID.rawValue
        }) else {
            return
        }

        let previousSnapshot = snapshot
        let wasSubscribed = record.isSubscribed
        record.isSubscribed = false
        let url = URL(string: record.requestedURL)
        try saveAndPublish()
        if let url {
            do {
                try onSyncMutation?(.subscription(url: url, isSubscribed: false))
            } catch {
                record.isSubscribed = wasSubscribed
                try saveAndPublish()
                snapshot = previousSnapshot
                throw error
            }
        }
    }

    func applyRemoteUnfollow(podcastURL: URL) throws {
        guard let podcastURL = FeedURLNormalizer.normalize(podcastURL),
              let record = try podcastRecord(matching: podcastURL)
        else {
            return
        }

        record.isSubscribed = false
        try saveAndPublish()
    }

    func applyRemoteEpisodeActions(_ actions: [GPodderEpisodeAction]) throws {
        guard !actions.isEmpty else { return }

        let lookup = try remoteEpisodeActionLookup()
        var actionsByRecord: [String: GPodderEpisodeAction] = [:]
        for action in actions {
            guard let podcastURL = FeedURLNormalizer.normalize(action.podcast),
                  let podcast = lookup.podcastsByURL[podcastURL.absoluteString],
                  let record = remoteEpisodeRecord(for: action, podcast: podcast, lookup: lookup)
            else {
                continue
            }
            if let existing = actionsByRecord[record.stableID],
               !Self.remoteActionPrecedes(action, existing) {
                continue
            }
            actionsByRecord[record.stableID] = action
        }

        let playback = try context.fetch(FetchDescriptor<StoredPlaybackRecord>()).first
        var currentPositionChange: (EpisodeID, TimeInterval)?
        var changed = false
        for (stableID, action) in actionsByRecord {
            guard let record = lookup.recordsByID[stableID] else { continue }
            let result = applyRemoteAction(action, record: record, playback: playback)
            changed = result.changed || changed
            if playback?.currentEpisodeKey == record.stableID,
               let position = result.progress {
                currentPositionChange = (
                    EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid),
                    position
                )
            }
        }
        if changed {
            try saveAndPublish()
        }
        if let currentPositionChange {
            onRemotePlaybackPosition?(currentPositionChange.0, currentPositionChange.1)
        }

    }

    private struct RemoteEpisodeActionLookup {
        let podcastsByURL: [String: StoredPodcastRecord]
        let recordsByID: [String: StoredEpisodeRecord]
        let recordsByFeedAndEnclosure: [String: [String: StoredEpisodeRecord]]
    }

    private func remoteEpisodeActionLookup() throws -> RemoteEpisodeActionLookup {
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        let recordsByID = Dictionary(uniqueKeysWithValues: episodes.map { ($0.stableID, $0) })
        var podcastsByURL: [String: StoredPodcastRecord] = [:]
        var recordsByFeedAndEnclosure: [String: [String: StoredEpisodeRecord]] = [:]

        for podcast in podcasts {
            if podcastsByURL[podcast.requestedURL] == nil {
                podcastsByURL[podcast.requestedURL] = podcast
            }
            if podcastsByURL[podcast.effectiveURL] == nil {
                podcastsByURL[podcast.effectiveURL] = podcast
            }
        }
        for record in episodes where recordsByFeedAndEnclosure[record.feedID]?[record.enclosureURL] == nil {
            recordsByFeedAndEnclosure[record.feedID, default: [:]][record.enclosureURL] = record
        }

        return RemoteEpisodeActionLookup(
            podcastsByURL: podcastsByURL,
            recordsByID: recordsByID,
            recordsByFeedAndEnclosure: recordsByFeedAndEnclosure
        )
    }

    private func applyRemoteAction(
        _ action: GPodderEpisodeAction,
        record: StoredEpisodeRecord,
        playback: StoredPlaybackRecord?
    ) -> (changed: Bool, progress: TimeInterval?) {
        var changed = false
        if action.action == "play",
           let total = action.total,
           total > 0 {
            let duration = TimeInterval(total)
            let position = TimeInterval(action.position ?? total)
            if ProgressRules.isComplete(position: position, duration: duration),
               !ProgressRules.hasKnownDuration(record.duration) {
                record.duration = duration
                changed = true
            }
        }
        guard let progress = remoteEpisodeProgress(for: action, record: record) else {
            return (changed, nil)
        }

        if record.progress != progress {
            record.progress = progress
            changed = true
        }
        if let playback,
           playback.currentEpisodeKey == record.stableID,
           playback.position != progress {
            playback.position = progress
            changed = true
        }
        return (changed, progress)
    }

    private func remoteEpisodeRecord(
        for action: GPodderEpisodeAction,
        podcast: StoredPodcastRecord,
        lookup: RemoteEpisodeActionLookup
    ) -> StoredEpisodeRecord? {
        if let guid = action.guid, !guid.isEmpty {
            let id = EpisodeID(feedID: FeedID(rawValue: podcast.feedID), guid: guid)
            if let record = lookup.recordsByID[Self.episodeIDString(id)] {
                return record
            }
        }

        guard let enclosureURL = URL(string: action.episode) else { return nil }
        return lookup.recordsByFeedAndEnclosure[podcast.feedID]?[enclosureURL.absoluteString]
    }

    private static func remoteActionPrecedes(
        _ lhs: GPodderEpisodeAction,
        _ rhs: GPodderEpisodeAction
    ) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        let lhsIsComplete = remoteActionIsComplete(lhs)
        if lhsIsComplete != remoteActionIsComplete(rhs) {
            return lhsIsComplete
        }
        let lhsPosition = lhs.position ?? 0
        let rhsPosition = rhs.position ?? 0
        if lhsPosition != rhsPosition {
            return lhsPosition > rhsPosition
        }
        return remoteActionIdentifier(lhs) < remoteActionIdentifier(rhs)
    }

    private static func remoteActionIsComplete(_ action: GPodderEpisodeAction) -> Bool {
        guard action.action == "play",
              let total = action.total,
              total > 0
        else {
            return false
        }
        return ProgressRules.isComplete(
            position: TimeInterval(action.position ?? 0),
            duration: TimeInterval(total)
        )
    }

    private static func remoteActionIdentifier(_ action: GPodderEpisodeAction) -> String {
        [
            action.podcast,
            action.guid ?? "",
            action.episode,
            action.action,
            String(action.position ?? 0),
            String(action.started ?? 0),
            String(action.total ?? 0),
            action.device ?? ""
        ].joined(separator: "\u{1F}")
    }

    private func remoteEpisodeProgress(
        for action: GPodderEpisodeAction,
        record: StoredEpisodeRecord
    ) -> TimeInterval? {
        switch action.action.lowercased() {
        case "new":
            return 0
        case "play":
            let position = action.position.map(TimeInterval.init)
                ?? action.total.map(TimeInterval.init)
                ?? record.duration
                ?? 0
            if let remoteDuration = action.total.map(TimeInterval.init),
               ProgressRules.isComplete(position: position, duration: remoteDuration),
               let localDuration = record.duration {
                return localDuration
            }
            return ProgressRules.clampedPosition(position, duration: record.duration)
        default:
            return nil
        }
    }

    private struct PodcastRollbackState {
        let isSubscribed: Bool
        let title: String
        let author: String?
        let description: String?
        let artworkURL: String?

        init(_ record: StoredPodcastRecord) {
            isSubscribed = record.isSubscribed
            title = record.title
            author = record.author
            description = record.podcastDescription
            artworkURL = record.artworkURL
        }

        func restore(_ record: StoredPodcastRecord) {
            record.isSubscribed = isSubscribed
            record.title = title
            record.author = author
            record.podcastDescription = description
            record.artworkURL = artworkURL
        }
    }

    private struct EpisodeRollbackState {
        let title: String
        let author: String?
        let description: String?
        let enclosureURL: String
        let publicationDate: Date?
        let duration: TimeInterval?
        let artworkURL: String?
        let sourceOrder: Int
        let chaptersData: Data?

        init(_ record: StoredEpisodeRecord) {
            title = record.title
            author = record.author
            description = record.episodeDescription
            enclosureURL = record.enclosureURL
            publicationDate = record.publicationDate
            duration = record.duration
            artworkURL = record.artworkURL
            sourceOrder = record.sourceOrder
            chaptersData = record.chaptersData
        }

        func restore(_ record: StoredEpisodeRecord) {
            record.title = title
            record.author = author
            record.episodeDescription = description
            record.enclosureURL = enclosureURL
            record.publicationDate = publicationDate
            record.duration = duration
            record.artworkURL = artworkURL
            record.sourceOrder = sourceOrder
            record.chaptersData = chaptersData
        }
    }

    private struct FollowRollbackSnapshot {
        let library: LibrarySnapshot
        let podcast: PodcastRollbackState?
        let episodes: [String: EpisodeRollbackState]
    }

    private struct FollowRecordResult {
        let record: StoredPodcastRecord
        let outcome: FollowOutcome
        let previousState: PodcastRollbackState?
    }

    private func rollbackFollow(
        _ record: StoredPodcastRecord,
        feedID: String,
        to rollback: FollowRollbackSnapshot
    ) throws {
        if let podcast = rollback.podcast {
            podcast.restore(record)
        } else {
            context.delete(record)
        }
        let episodes = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        for episode in episodes where episode.feedID == feedID {
            guard let previousEpisode = rollback.episodes[episode.stableID] else {
                context.delete(episode)
                continue
            }
            previousEpisode.restore(episode)
        }
        try saveAndPublish()
        snapshot = rollback.library
    }

    private func followRecord(
        for podcast: Podcast,
        requestedURL: URL,
        effectiveURL: URL,
        matching aliases: Set<String>,
        in podcasts: [StoredPodcastRecord]
    ) -> FollowRecordResult {
        if let existing = podcasts.first(where: {
            aliases.contains($0.requestedURL) || aliases.contains($0.effectiveURL)
        }) {
            let previousState = PodcastRollbackState(existing)
            if existing.isSubscribed {
                return FollowRecordResult(
                    record: existing,
                    outcome: .alreadyFollowing(FeedID(rawValue: existing.feedID)),
                    previousState: previousState
                )
            }
            existing.isSubscribed = true
            return FollowRecordResult(
                record: existing,
                outcome: .followed(FeedID(rawValue: existing.feedID)),
                previousState: previousState
            )
        }

        let record = StoredPodcastRecord(
            feedID: UUID().uuidString.lowercased(),
            requestedURL: requestedURL.absoluteString,
            effectiveURL: effectiveURL.absoluteString,
            title: podcast.title,
            author: podcast.author,
            podcastDescription: podcast.description,
            artworkURL: podcast.artworkURL?.absoluteString,
            followedOrder: (podcasts.map(\.followedOrder).max() ?? -1) + 1,
            isSubscribed: true
        )
        context.insert(record)
        return FollowRecordResult(
            record: record,
            outcome: .followed(FeedID(rawValue: record.feedID)),
            previousState: nil
        )
    }

    private func follow(_ podcast: Podcast, emittingSyncMutation: Bool) throws -> FollowOutcome {
        guard let requestedURL = FeedURLNormalizer.normalize(podcast.requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(podcast.effectiveURL)
        else {
            throw LibraryStoreError.invalidFeedURL
        }

        let aliases = Set([requestedURL.absoluteString, effectiveURL.absoluteString])
        let podcasts = try context.fetch(FetchDescriptor<StoredPodcastRecord>())
        let previousSnapshot = snapshot
        let follow = followRecord(
            for: podcast,
            requestedURL: requestedURL,
            effectiveURL: effectiveURL,
            matching: aliases,
            in: podcasts
        )
        let record = follow.record
        let outcome = follow.outcome
        let previousPodcastState = follow.previousState
        let recordFeedID = record.feedID
        let previousEpisodes = Dictionary(uniqueKeysWithValues: try context
            .fetch(FetchDescriptor<StoredEpisodeRecord>())
            .filter { $0.feedID == recordFeedID }
            .map { ($0.stableID, EpisodeRollbackState($0)) })
        let rollback = FollowRollbackSnapshot(
            library: previousSnapshot,
            podcast: previousPodcastState,
            episodes: previousEpisodes
        )

        record.title = podcast.title
        record.author = podcast.author
        record.podcastDescription = podcast.description
        record.artworkURL = podcast.artworkURL?.absoluteString
        try upsert(podcast.episodes, feedID: recordFeedID)
        try saveAndPublish()
        if emittingSyncMutation, case .followed = outcome {
            do {
                try onSyncMutation?(.subscription(url: requestedURL, isSubscribed: true))
            } catch {
                try rollbackFollow(record, feedID: recordFeedID, to: rollback)
                throw error
            }
        }
        return outcome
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

    // swiftlint:disable:next function_parameter_count cyclomatic_complexity function_body_length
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

        let previousSnapshot = snapshot
        let previousQueuePositions = records.map { ($0, $0.queuePosition) }
        let playbacks = try context.fetch(FetchDescriptor<StoredPlaybackRecord>())
        let playback = playbacks.first ?? StoredPlaybackRecord()
        let insertedPlayback = playbacks.isEmpty
        let previousPlayback = (
            currentEpisodeKey: playback.currentEpisodeKey,
            position: playback.position,
            rate: playback.rate,
            sleepDeadline: playback.sleepDeadline,
            sleepEndEpisodeKey: playback.sleepEndEpisodeKey
        )
        let previousProgress = currentRecord?.progress
        if insertedPlayback {
            context.insert(playback)
        }

        for record in records {
            record.queuePosition = queue.firstIndex {
                Self.episodeIDString($0) == record.stableID
            }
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
        let mutation: GPodderEpisodeAction?
        if let currentRecord,
           episodeID != snapshot.current || normalized != snapshot.position {
            mutation = episodeMutation(for: currentRecord, action: "play")
        } else {
            mutation = nil
        }
        try saveAndPublish()
        if let mutation {
            do {
                try onSyncMutation?(.episode(mutation))
            } catch {
                for (record, queuePosition) in previousQueuePositions {
                    record.queuePosition = queuePosition
                }
                if insertedPlayback {
                    context.delete(playback)
                } else {
                    playback.currentEpisodeKey = previousPlayback.currentEpisodeKey
                    playback.position = previousPlayback.position
                    playback.rate = previousPlayback.rate
                    playback.sleepDeadline = previousPlayback.sleepDeadline
                    playback.sleepEndEpisodeKey = previousPlayback.sleepEndEpisodeKey
                }
                if let previousProgress {
                    currentRecord?.progress = previousProgress
                }
                try saveAndPublish()
                snapshot = previousSnapshot
                throw error
            }
        }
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

        let action: String?
        switch (record.downloadRelativePath != nil, metadata != nil) {
        case (false, true):
            action = "download"
        case (true, false):
            action = "delete"
        default:
            action = nil
        }
        let previousPath = record.downloadRelativePath
        let previousByteCount = record.downloadByteCount
        record.downloadRelativePath = metadata?.relativePath
        record.downloadByteCount = metadata?.byteCount
        try saveAndPublish()
        if let action, let mutation = episodeMutation(for: record, action: action) {
            do {
                try onSyncMutation?(.episode(mutation))
            } catch {
                record.downloadRelativePath = previousPath
                record.downloadByteCount = previousByteCount
                try saveAndPublish()
                throw error
            }
        }
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) throws {
        let records = try context.fetch(FetchDescriptor<StoredEpisodeRecord>())
        guard let record = records.first(where: { $0.stableID == Self.episodeIDString(episodeID) }) else {
            throw LibraryStoreError.unknownEpisode(episodeID)
        }

        let previousSnapshot = snapshot
        let previousProgress = record.progress
        if isPlayed {
            guard let duration = record.duration, ProgressRules.hasKnownDuration(duration) else {
                throw LibraryStoreError.durationUnavailable
            }
            guard !ProgressRules.isComplete(position: record.progress, duration: duration) else {
                return
            }
            record.progress = duration
        } else {
            guard record.progress != 0 else {
                return
            }
            record.progress = 0
        }
        let mutation = episodeMutation(for: record, action: isPlayed ? "play" : "new")
        try saveAndPublish()
        if let mutation {
            do {
                try onSyncMutation?(.episode(mutation))
            } catch {
                record.progress = previousProgress
                try saveAndPublish()
                snapshot = previousSnapshot
                throw error
            }
        }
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
            if ProgressRules.hasKnownDuration(episode.duration) || !ProgressRules.hasKnownDuration(record.duration) {
                record.duration = episode.duration
            }
            record.artworkURL = episode.artworkURL?.absoluteString
            record.sourceOrder = sourceOrder
            record.chaptersData = try chapterEncoder.encode(episode.chapters)
        }
    }

    private func podcastRecord(matching podcastURL: URL) throws -> StoredPodcastRecord? {
        try context.fetch(FetchDescriptor<StoredPodcastRecord>()).first {
            $0.requestedURL == podcastURL.absoluteString || $0.effectiveURL == podcastURL.absoluteString
        }
    }

    private func episodeMutation(
        for record: StoredEpisodeRecord,
        action: String
    ) -> GPodderEpisodeAction? {
        guard let podcast = try? context.fetch(FetchDescriptor<StoredPodcastRecord>()).first(where: {
            $0.feedID == record.feedID
        }) else {
            return nil
        }
        let total = record.duration.map(Self.wholeSeconds)
        return GPodderEpisodeAction(
            podcast: podcast.requestedURL,
            episode: record.enclosureURL,
            guid: record.guid,
            action: action,
            timestamp: Int(Date().timeIntervalSince1970),
            position: Self.wholeSeconds(record.progress),
            started: total.map { _ in 0 },
            total: total,
            device: nil
        )
    }

    private static func wholeSeconds(_ value: TimeInterval) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        return value >= TimeInterval(Int.max) ? Int.max : Int(value)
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

        let episodes = storedEpisodes(from: episodeRecords)
        let episodeIDs = Dictionary(uniqueKeysWithValues: episodeRecords.map {
            ($0.stableID, EpisodeID(feedID: FeedID(rawValue: $0.feedID), guid: $0.guid))
        })
        let queue = episodeRecords
            .compactMap { record in record.queuePosition.map { ($0, record.stableID) } }
            .sorted { $0.0 < $1.0 }
            .compactMap { episodeIDs[$0.1] }
        let downloads = downloadMetadata(from: episodes)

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

    private static func downloadMetadata(
        from episodes: [StoredEpisode]
    ) -> [EpisodeID: DownloadMetadata] {
        Dictionary(uniqueKeysWithValues: episodes.compactMap { episode in
            episode.download.map { (episode.id, $0) }
        })
    }

    private static func storedEpisodes(from records: [StoredEpisodeRecord]) -> [StoredEpisode] {
        let chapterDecoder = JSONDecoder()
        return records
            .sorted { ($0.feedID, $0.sourceOrder, $0.guid) < ($1.feedID, $1.sourceOrder, $1.guid) }
            .map { record in
                let episodeID = EpisodeID(feedID: FeedID(rawValue: record.feedID), guid: record.guid)
                let download = record.downloadRelativePath.flatMap { path in
                    record.downloadByteCount.map { DownloadMetadata(relativePath: path, byteCount: $0) }
                }
                let chapters = record.chaptersData.flatMap {
                    try? chapterDecoder.decode([Chapter].self, from: $0)
                } ?? []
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
    }
}
// swiftlint:enable file_length
