import Foundation
import FeedHouseCore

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
    /// Identity across devices (`PodcastGUID`); `feedID` is only meaningful in this library.
    let podcastGUID: String
    /// When this iPhone followed it, when known; set only for follows after follow dates began to be recorded.
    let followedAt: Date?
    /// The proxy source that alone has this show; nil for shows with a publisher's feed.
    let provider: String?
    init(
        feedID: FeedID, requestedURL: URL, effectiveURL: URL, title: String,
        author: String?, description: String?, artworkURL: URL?, websiteURL: URL?,
        categories: [PodcastCategory], copyright: String?,
        podcastGUID: String? = nil,
        followedAt: Date? = nil,
        provider: String? = nil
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
        self.podcastGUID = podcastGUID ?? PodcastGUID.derived(from: effectiveURL)
        self.followedAt = followedAt
        self.provider = provider
    }
}

/// When a followed feed was last checked and may next be fetched. Kept apart from `StoredPodcast` so feed
/// scheduling, which changes on every refresh, doesn't republish the podcasts screens show.
struct FeedSchedule: Equatable, Sendable {
    let lastCheckedAt: Date?
    let nextAttemptAt: Date?
}

/// An episode as the library keeps it in memory. Show notes are left out, since every episode stays resident;
/// read them with `LibraryStore.episodeNotes(id:)`.
struct StoredEpisode: Equatable, Sendable {
    let id: EpisodeID
    let title: String
    let author: String?
    let enclosureURL: URL
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let progress: TimeInterval
    let listening: ListeningState
    let controlRevision: Int64
    let lastListenedAt: Date?
    private let chapterStorage: StoredEpisodeDecodedStorage<[Chapter]>
    /// Nil until chapters were made from the transcript, so most episodes allocate nothing for it.
    private let generatedChapterStorage: StoredEpisodeDecodedStorage<[Chapter]>?
    private let transcriptStorage: StoredEpisodeDecodedStorage<[TranscriptLink]>
    let download: DownloadMetadata?
    /// The feed's language, lowercased (for example `en-us`).
    let language: String?
    /// The feed's `<itunes:episodeType>`; nil when it doesn't say.
    let episodeType: EpisodeType?
    /// The feed's `<feedhouse:segments url>`: where the episode's published sections are fetched.
    let segmentsURL: URL?
    /// The item's `<podcast:chapters url>`: JSON chapters fetched when the feed has no inline ones.
    let chaptersURL: URL?
    /// Set when a FeedHouse proxy timed this episode's chapters, segments and transcript on a file: their times are
    /// positions in a file of exactly this many bytes, so they apply only to audio of that length. nil: they follow
    /// the ad-free timeline. 0: a timeline the app can't check.
    let fileTimelineSize: Int64?
    var isPlayed: Bool { listening.isPlayed }
    var isListened: Bool { listening.isPlayed || listening.furthestPosition > 0 }

    /// The feed's chapters, or those made from the transcript when the feed has none.
    var chapters: [Chapter] {
        let declared = chapterStorage.value
        return declared.isEmpty ? generatedChapterStorage?.value ?? [] : declared
    }

    /// Chapters were made from the transcript, even if it gave none.
    var chaptersWereGenerated: Bool {
        generatedChapterStorage != nil
    }

    /// How the chapters made from the transcript were made; nil when none were, or before origins were saved.
    let generatedChaptersOrigin: ChapterOrigin?

    /// Chapters should be made from the transcript: the feed has none, and none were made yet or, with a cloud model
    /// connected, those made on the device are only opening words or none at all.
    func needsGeneratedChapters(cloudConnected: Bool) -> Bool {
        guard !hasFeedChapters else { return false }
        return !chaptersWereGenerated || cloudConnected && generatedChaptersOrigin?.cloudWouldHelp == true
    }

    var hasFeedChapters: Bool {
        !chapterStorage.value.isEmpty
    }

    var transcripts: [TranscriptLink] {
        transcriptStorage.value
    }

    init(
        id: EpisodeID,
        title: String,
        author: String?,
        enclosureURL: URL,
        publicationDate: Date?,
        duration: TimeInterval?,
        artworkURL: URL?,
        progress: TimeInterval,
        listening: ListeningState,
        controlRevision: Int64,
        lastListenedAt: Date?,
        download: DownloadMetadata?,
        chaptersData: Data?,
        transcriptsData: Data? = nil,
        language: String? = nil,
        generatedChaptersData: Data? = nil,
        generatedChaptersOrigin: ChapterOrigin? = nil,
        episodeType: EpisodeType? = nil,
        segmentsURL: URL? = nil,
        chaptersURL: URL? = nil,
        fileTimelineSize: Int64? = nil
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.enclosureURL = enclosureURL
        self.publicationDate = publicationDate
        self.duration = duration
        self.artworkURL = artworkURL
        self.listening = listening
        self.controlRevision = controlRevision
        self.progress = progress
        self.lastListenedAt = lastListenedAt
        self.download = download
        chapterStorage = StoredEpisodeDecodedStorage(data: chaptersData)
        generatedChapterStorage = generatedChaptersData.map { StoredEpisodeDecodedStorage(data: $0) }
        self.generatedChaptersOrigin = generatedChaptersOrigin
        transcriptStorage = StoredEpisodeDecodedStorage(data: transcriptsData)
        self.language = language
        self.episodeType = episodeType
        self.segmentsURL = segmentsURL
        self.chaptersURL = chaptersURL
        self.fileTimelineSize = fileTimelineSize
    }

    /// Whether the audio that plays, `audioBytes` long once known, is the file the episode's timed artifacts were
    /// made from.
    func timelineCheck(audioBytes: Int64?) -> TimelineCheck {
        guard let expected = fileTimelineSize else { return .matches }
        guard let audioBytes else { return .pending }
        return expected > 0 && audioBytes == expected ? .matches : .mismatch
    }
}

/// Whether an episode's chapters, segments and transcript timings apply to the audio at hand.
enum TimelineCheck: Equatable, Sendable {
    /// Ad-free timeline, or the audio is exactly the file the times were made on.
    case matches
    /// A file timeline whose audio length isn't known yet; nothing timed applies until it is.
    case pending
    case mismatch

    var allowsTimedArtifacts: Bool { self == .matches }
}

/// Decodes an encoded episode list on first read, so building a library snapshot doesn't decode every episode's.
private final class StoredEpisodeDecodedStorage<Value: RangeReplaceableCollection & Decodable & Sendable>:
    @unchecked Sendable, Equatable {
    private let data: Data?
    private let lock = NSLock()
    private var cachedValue: Value?

    init(data: Data?) {
        self.data = data
    }

    var value: Value {
        lock.withLock {
            if let cachedValue {
                return cachedValue
            }
            let decoded = data.flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? Value()
            cachedValue = decoded
            return decoded
        }
    }

    static func == (lhs: StoredEpisodeDecodedStorage, rhs: StoredEpisodeDecodedStorage) -> Bool {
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

    /// A feed with no listened episode yields its unscheduled episodes published after `followedAt[feed]`.
    static func newEpisodes(
        _ episodes: [StoredEpisode], excluding scheduled: Set<EpisodeID>, followedAt: [FeedID: Date] = [:]
    ) -> [StoredEpisode] {
        let listenedFeeds = Set(episodes.lazy.filter(isListened).map(\.id.feedID))
        var reachedListened = Set<FeedID>()
        return newestFirst(episodes).compactMap { _, episode in
            let feedID = episode.id.feedID
            guard !reachedListened.contains(feedID) else { return nil }
            if isListened(episode) {
                reachedListened.insert(feedID)
                return nil
            }
            if scheduled.contains(episode.id) { return nil }
            if listenedFeeds.contains(feedID) { return episode }
            guard let since = followedAt[feedID], let date = episode.publicationDate, date > since else { return nil }
            return episode
        }
    }
}

/// How chapters were made from an episode's transcript, saved beside them.
enum ChapterOrigin: Equatable, Sendable {
    /// Apple's on-device model titled them.
    case onDevice
    /// Named by their opening words: the on-device model isn't available or doesn't know the language.
    case openingWords
    /// The device has no text model for the language, so none were made.
    case unsupportedLanguage
    case cloud(model: String)

    init?(rawValue: String) {
        switch rawValue {
        case "onDevice": self = .onDevice
        case "openingWords": self = .openingWords
        case "unsupportedLanguage": self = .unsupportedLanguage
        default:
            guard rawValue.hasPrefix("cloud:") else { return nil }
            self = .cloud(model: String(rawValue.dropFirst("cloud:".count)))
        }
    }

    var rawValue: String {
        switch self {
        case .onDevice: "onDevice"
        case .openingWords: "openingWords"
        case .unsupportedLanguage: "unsupportedLanguage"
        case .cloud(let model): "cloud:\(model)"
        }
    }

    /// A cloud model would make better chapters than these.
    var cloudWouldHelp: Bool {
        self == .openingWords || self == .unsupportedLanguage
    }
}

struct DownloadMetadata: Equatable, Sendable {
    let relativePath: String
    let byteCount: Int64
}

/// The playback session as stored in the library: what is current, where, and what comes next.
struct PlaybackSessionState: Equatable, Sendable {
    let current: EpisodeID?
    let position: TimeInterval
    let queue: [EpisodeID]
    let rate: Double
    let sleepDeadline: Date?
    let sleepEndEpisode: EpisodeID?
    let sessionRevision: Int64
    let didReachEnd: Bool
    let pausedAt: Date?

    static let empty = PlaybackSessionState(
        current: nil, position: 0, queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil,
        sessionRevision: 0, didReachEnd: false, pausedAt: nil
    )

    var scheduledEpisodeIDs: Set<EpisodeID> {
        var ids = Set(queue)
        if let current { ids.insert(current) }
        return ids
    }
}

/// The whole library at one moment. `LibraryStore` publishes it in slices (`LibrarySnapshotChanges`), so a
/// screen only redraws for the slice it reads.
struct LibrarySnapshot: Equatable, Sendable {
    let podcasts: [StoredPodcast]
    /// Podcasts stored but not followed, by feed: what plays from them still shows their title and artwork.
    let unfollowedPodcasts: [FeedID: StoredPodcast]
    let feedSchedules: [FeedID: FeedSchedule]
    let episodes: [StoredEpisode]
    let downloads: [EpisodeID: DownloadMetadata]
    let session: PlaybackSessionState
    /// Derived from the slices above whenever they change.
    let recent: RecentEpisodes

    /// Derives the recent pool; build snapshots with this on the database actor. With `previousRecent` and
    /// `changedFeeds`, only those feeds' summaries are recomputed.
    init(
        podcasts: [StoredPodcast], unfollowedPodcasts: [FeedID: StoredPodcast] = [:],
        feedSchedules: [FeedID: FeedSchedule], episodes: [StoredEpisode],
        downloads: [EpisodeID: DownloadMetadata], session: PlaybackSessionState,
        previousRecent: RecentEpisodes? = nil, changedFeeds: Set<FeedID>? = nil
    ) {
        self.init(
            podcasts: podcasts, unfollowedPodcasts: unfollowedPodcasts, feedSchedules: feedSchedules,
            episodes: episodes, downloads: downloads,
            session: session, recent: RecentEpisodes(
                podcasts: podcasts, episodes: episodes, session: session,
                previous: previousRecent, changedFeeds: changedFeeds
            )
        )
    }

    /// Reassembles a snapshot from published slices without deriving the pool again.
    init(
        podcasts: [StoredPodcast], unfollowedPodcasts: [FeedID: StoredPodcast] = [:],
        feedSchedules: [FeedID: FeedSchedule], episodes: [StoredEpisode],
        downloads: [EpisodeID: DownloadMetadata], session: PlaybackSessionState, recent: RecentEpisodes
    ) {
        self.podcasts = podcasts
        self.unfollowedPodcasts = unfollowedPodcasts
        self.feedSchedules = feedSchedules
        self.episodes = episodes
        self.downloads = downloads
        self.session = session
        self.recent = recent
    }

    static let empty = LibrarySnapshot(
        podcasts: [], feedSchedules: [:], episodes: [], downloads: [:], session: .empty
    )

    var current: EpisodeID? { session.current }
    var position: TimeInterval { session.position }
    var queue: [EpisodeID] { session.queue }
    var rate: Double { session.rate }
    var sleepDeadline: Date? { session.sleepDeadline }
    var sleepEndEpisode: EpisodeID? { session.sleepEndEpisode }
    var sessionRevision: Int64 { session.sessionRevision }
    var didReachEnd: Bool { session.didReachEnd }
    var pausedAt: Date? { session.pausedAt }
}

/// The slices of a snapshot that differ from the last published one; nil means unchanged.
struct LibrarySnapshotChanges: Sendable {
    var podcasts: [StoredPodcast]?
    var unfollowedPodcasts: [FeedID: StoredPodcast]?
    var feedSchedules: [FeedID: FeedSchedule]?
    var episodes: [StoredEpisode]?
    /// With `episodes`: the episodes that are new or differ, and those that are gone, so the store notifies only
    /// screens showing them.
    var changedEpisodes: [StoredEpisode] = []
    var removedEpisodeIDs: Set<EpisodeID> = []
    var downloads: [EpisodeID: DownloadMetadata]?
    var session: PlaybackSessionState?
    var recent: RecentEpisodes?

    var isEmpty: Bool {
        podcasts == nil && unfollowedPodcasts == nil && feedSchedules == nil && episodes == nil && downloads == nil
            && session == nil
            && recent == nil
    }

    /// `editedPositions`: when episodes were only edited in place, where they sit; then only those are
    /// compared instead of the whole list.
    init(from old: LibrarySnapshot, to new: LibrarySnapshot, editedPositions: [Int]? = nil) {
        podcasts = new.podcasts == old.podcasts ? nil : new.podcasts
        unfollowedPodcasts = new.unfollowedPodcasts == old.unfollowedPodcasts ? nil : new.unfollowedPodcasts
        feedSchedules = new.feedSchedules == old.feedSchedules ? nil : new.feedSchedules
        if let editedPositions, old.episodes.count == new.episodes.count {
            changedEpisodes = editedPositions
                .filter { old.episodes[$0] != new.episodes[$0] }
                .map { new.episodes[$0] }
            if !changedEpisodes.isEmpty { episodes = new.episodes }
        } else if new.episodes != old.episodes {
            episodes = new.episodes
            let previous = Dictionary(old.episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            changedEpisodes = new.episodes.filter { previous[$0.id] != $0 }
            removedEpisodeIDs = Set(previous.keys).subtracting(new.episodes.map(\.id))
        }
        downloads = new.downloads == old.downloads ? nil : new.downloads
        session = new.session == old.session ? nil : new.session
        recent = new.recent == old.recent ? nil : new.recent
    }
}

/// A feed's episode counts and latest episodes, so screens don't read the feed's episodes to find them.
struct FeedEpisodeSummary: Equatable, Sendable {
    let total: Int
    /// The newest `RecentEpisodes.latestPerFeed` episodes, newest first.
    let latest: [EpisodeID]
    /// The newest `RecentEpisodes.newestPerFeed` episodes, newest first, played or not: what a Per podcast limit
    /// counts over. `latest` is its first few.
    let newest: [EpisodeID]
    /// Unlistened, unscheduled episodes newer than the newest listened one; zero until one has been listened to.
    let new: Int
    /// What Catch Up would cover: like `new`, but a feed never listened to counts all its episodes.
    let catchUp: Int
    /// The newest of those, which Home offers as the feed's release.
    let newestNew: EpisodeID?
    /// What a group plays from the feed: the unlistened episodes newer than the newest listened one, newest first and
    /// including queued or current ones; only the newest episode when none was listened to; empty when unfollowed.
    let unlistenedRecent: [EpisodeID]
}

/// The small pool of episodes most screens show, so they don't observe the whole library: each feed's latest
/// episodes and its newest new one, the most recently listened unfinished ones, and everything current, queued
/// or downloaded. Built on the database actor with the rest of the snapshot. It holds IDs, so it changes only
/// when membership or counts do; screens read each episode by ID and redraw only for the ones they show.
struct RecentEpisodes: Equatable, Sendable {
    static let latestPerFeed = 5
    /// Covers every Per podcast limit (`GroupEpisodeFilters.perPodcastLimitOptions`).
    static let newestPerFeed = 10
    static let inProgressLimit = 10

    /// In library order, like `LibrarySnapshot.episodes`, so newest-first ties break the same way.
    let episodeIDs: [EpisodeID]
    let summaries: [FeedID: FeedEpisodeSummary]
    /// Kept with the pool so screens that hide queued episodes don't observe the session, which playback
    /// progress republishes.
    let queuedEpisodeIDs: Set<EpisodeID>

    /// Episodes come grouped by feed, as `LibrarySnapshot.episodes` keeps them. With `previous` and
    /// `changedFeeds`, other feeds keep their previous summaries.
    init(
        podcasts: [StoredPodcast], episodes: [StoredEpisode], session: PlaybackSessionState,
        previous: RecentEpisodes? = nil, changedFeeds: Set<FeedID>? = nil
    ) {
        queuedEpisodeIDs = Set(session.queue)
        let followed = Set(podcasts.map(\.feedID))
        let followedAt = Dictionary(podcasts.compactMap { podcast in
            podcast.followedAt.map { (podcast.feedID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let scheduled = session.scheduledEpisodeIDs
        let reusable = changedFeeds.flatMap { changed in previous.map { ($0.summaries, changed) } }
        var summaries: [FeedID: FeedEpisodeSummary] = [:]
        var start = episodes.startIndex
        while start < episodes.endIndex {
            let feedID = episodes[start].id.feedID
            let end = episodes[start...].firstIndex { $0.id.feedID != feedID } ?? episodes.endIndex
            if let reusable, !reusable.1.contains(feedID), let summary = reusable.0[feedID] {
                summaries[feedID] = summary
            } else {
                summaries[feedID] = Self.summary(
                    of: episodes[start..<end], followed: followed.contains(feedID),
                    followedAt: followedAt[feedID], scheduled: scheduled
                )
            }
            start = end
        }
        var members = scheduled
        for summary in summaries.values {
            members.formUnion(summary.latest)
            if let newestNew = summary.newestNew { members.insert(newestNew) }
        }
        var inProgress: [StoredEpisode] = []
        for episode in episodes {
            if episode.download != nil { members.insert(episode.id) }
            if episode.isListened && !episode.isPlayed && episode.id != session.current
                && followed.contains(episode.id.feedID) {
                inProgress.append(episode)
            }
        }
        let recentlyListened = inProgress
            .sorted {
                ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .prefix(Self.inProgressLimit)
        members.formUnion(recentlyListened.map(\.id))
        episodeIDs = episodes.lazy.map(\.id).filter { members.contains($0) }
        self.summaries = summaries
    }

    /// One feed's summary from its episodes; unfollowed feeds only count theirs.
    private static func summary(
        of episodes: ArraySlice<StoredEpisode>, followed: Bool, followedAt: Date?, scheduled: Set<EpisodeID>
    ) -> FeedEpisodeSummary {
        var latest: [EpisodeID] = []
        var newest: [EpisodeID] = []
        var newCount = 0
        var newestNew: EpisodeID?
        var newestEpisode: EpisodeID?
        var unlistened: [EpisodeID] = []
        var sinceFollow: [EpisodeID] = []
        var sinceFollowNew = 0
        var newestSinceFollowNew: EpisodeID?
        var reachedListened = false
        // Without any listened episode only the newest is kept, so skip collecting the rest (catchUp still counts).
        let anyListened = followed && episodes.contains(where: RecentEpisodeRules.isListened)
        if followed {
            for (_, episode) in RecentEpisodeRules.newestFirst(Array(episodes)) {
                if newestEpisode == nil { newestEpisode = episode.id }
                if newest.count < newestPerFeed { newest.append(episode.id) }
                if latest.count < latestPerFeed { latest.append(episode.id) }
                if reachedListened {
                    if newest.count == newestPerFeed { break }
                    continue
                }
                if RecentEpisodeRules.isListened(episode) {
                    reachedListened = true
                } else {
                    if anyListened { unlistened.append(episode.id) }
                    let isScheduled = scheduled.contains(episode.id)
                    if !isScheduled {
                        newCount += 1
                        if newestNew == nil { newestNew = episode.id }
                    }
                    if let followedAt, let date = episode.publicationDate, date > followedAt {
                        sinceFollow.append(episode.id)
                        if !isScheduled {
                            sinceFollowNew += 1
                            if newestSinceFollowNew == nil { newestSinceFollowNew = episode.id }
                        }
                    }
                }
            }
        }
        return FeedEpisodeSummary(
            total: episodes.count,
            latest: latest,
            newest: newest,
            new: reachedListened ? newCount : sinceFollowNew,
            catchUp: newCount,
            newestNew: reachedListened ? newestNew : newestSinceFollowNew,
            unlistenedRecent: reachedListened
                ? unlistened : (sinceFollow.isEmpty ? newestEpisode.map { [$0] } ?? [] : sinceFollow)
        )
    }
}

extension LibrarySnapshot {
    var scheduledEpisodeIDs: Set<EpisodeID> { session.scheduledEpisodeIDs }

    static func downloadMetadata(from episodes: [StoredEpisode]) -> [EpisodeID: DownloadMetadata] {
        Dictionary(uniqueKeysWithValues: episodes.compactMap { episode in
            episode.download.map { (episode.id, $0) }
        })
    }
}


struct LibraryListProjection: Equatable, Sendable {
    let podcasts: [StoredPodcast]
    let latestEpisodeByFeed: [FeedID: EpisodeID]
    let recentUnplayedCountByFeed: [FeedID: Int]
}
extension LibraryListProjection {
    static func make(_ snapshot: LibrarySnapshot) -> LibraryListProjection {
        let followedFeeds = Set(snapshot.podcasts.map(\.feedID))
        let episodes = RecentEpisodeRules.newestFirst(snapshot.episodes)
        let scheduled = snapshot.scheduledEpisodeIDs
        var latest: [FeedID: (date: Date, id: EpisodeID)] = [:]
        var recentUnplayedCountByFeed: [FeedID: Int] = [:]
        var reachedPlayedEpisode: Set<FeedID> = []
        // Unscheduled episodes published after the follow date, seen before any listened one.
        var sinceFollowCount: [FeedID: Int] = [:]
        let followedAt = Dictionary(snapshot.podcasts.compactMap { podcast in
            podcast.followedAt.map { (podcast.feedID, $0) }
        }, uniquingKeysWith: { first, _ in first })
        for (_, episode) in episodes where followedFeeds.contains(episode.id.feedID) {
            let feedID = episode.id.feedID
            if latest[feedID] == nil {
                latest[feedID] = (episode.publicationDate ?? .distantPast, episode.id)
            }
            guard !reachedPlayedEpisode.contains(feedID) else { continue }
            if RecentEpisodeRules.isListened(episode) {
                reachedPlayedEpisode.insert(feedID)
            } else if !scheduled.contains(episode.id) {
                recentUnplayedCountByFeed[feedID, default: 0] += 1
                if let followedAt = followedAt[feedID], let date = episode.publicationDate, date > followedAt {
                    sinceFollowCount[feedID, default: 0] += 1
                }
            }
        }
        for (feedID, count) in sinceFollowCount where !reachedPlayedEpisode.contains(feedID) {
            if count > 0 {
                recentUnplayedCountByFeed[feedID] = count
            } else {
                recentUnplayedCountByFeed.removeValue(forKey: feedID)
            }
        }
        for feedID in recentUnplayedCountByFeed.keys where !reachedPlayedEpisode.contains(feedID)
            && sinceFollowCount[feedID] == nil {
            recentUnplayedCountByFeed.removeValue(forKey: feedID)
        }
        let podcasts = snapshot.podcasts.enumerated().sorted { lhs, rhs in
            let leftDate = latest[lhs.element.feedID]?.date ?? .distantPast
            let rightDate = latest[rhs.element.feedID]?.date ?? .distantPast
            return leftDate == rightDate ? lhs.offset < rhs.offset : leftDate > rightDate
        }.map(\.element)
        return LibraryListProjection(
            podcasts: podcasts,
            latestEpisodeByFeed: latest.mapValues { $0.id },
            recentUnplayedCountByFeed: recentUnplayedCountByFeed
        )
    }
}


enum FollowOutcome: Equatable, Sendable {
    case followed(FeedID)
    case alreadyFollowing(FeedID)
}

/// Marks a domain as having outbox work; it uploads with the next scheduled exchange, never immediately.
struct LibrarySyncRequest: Sendable {
    let domain: GPodderSyncDomain
}

struct LibraryDatabaseResult<Value: Sendable>: Sendable {
    let value: Value
    /// The slices that changed since the last publish; nil when nothing the library shows changed.
    let changes: LibrarySnapshotChanges?
    let libraryList: LibraryListProjection?
    let syncRequests: [LibrarySyncRequest]
    let listeningChanges: [EpisodeListeningChange]
    /// Podcasts merged into another: the GUID that went → the one that stayed, for per-podcast settings.
    let podcastGUIDChanges: [String: String]
}

enum GPodderSyncDomain: String, Codable, Sendable {
    case subscriptions = "subscription"
    case playback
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


struct FeedRefreshCommitResult: Sendable {
    var newEpisodes = 0
    var queuedAlerts = 0
    /// Why new episodes produced no alert; nil when alerts were queued or nothing was new.
    var alertSkipReason: String?
}

struct FeedRefreshCandidate: Sendable {
    let feedID: FeedID
    let url: URL
    let validators: FeedRequestValidators
    /// Only the proxy has the show: there is no publisher's feed to fall back to.
    let isProxyOnly: Bool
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
    let pausedAt: Date?

    init(queue: [EpisodeID], rate: Double, sleepDeadline: Date?,
         sleepEndEpisode: EpisodeID?, pausedAt: Date? = nil) {
        self.queue = queue
        self.rate = rate
        self.sleepDeadline = sleepDeadline
        self.sleepEndEpisode = sleepEndEpisode
        self.pausedAt = pausedAt
    }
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

/// Listening another player reported through sync, newer than anything listened to here.
struct RemotePlay: Equatable, Sendable {
    let episodeID: EpisodeID
    let date: Date
}

struct PlaybackCheckpoint: Sendable {
    let token: PlaybackSessionToken
    let position: TimeInterval
    let mediaDuration: TimeInterval?
    let occurredAt: Date
    let reason: PlaybackCheckpointReason
}

struct EpisodeListeningChange: Sendable {
    enum Origin: Sendable { case checkpoint, localExplicit, remote, companion }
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

#if DEBUG
/// Work counted by `LibraryDatabase` since the last reset.
struct LibraryWork: Equatable, Sendable {
    /// Snapshots built from every record instead of patched.
    var snapshotRebuilds = 0
    /// Records inserted, changed or deleted by saves.
    var savedModels = 0
    /// Episode records among `savedModels`.
    var savedEpisodeRows = 0
    var fetchCalls = 0
    /// Records of every kind loaded by fetches.
    var rowsFetched = 0
    /// Episode records loaded by fetches.
    var episodeRowsFetched = 0
}
#endif
