import FeedHouseCore
import Foundation

/// Live updates: a group that has them queues its podcasts' new episodes as they come out. Feed refresh (in the
/// foreground and in background refreshes alike) hands over the episodes each successful commit inserted
/// (`FeedRefreshCommitResult.newEpisodeIDs`), so this never looks at the episode table: it reads the few episodes
/// that are new.
@MainActor
final class GroupAutomation {
    private let groups: GroupLibrary
    private let library: LibraryStore
    private let now: () -> Date
    private weak var player: PlayerProxy?
    private var reorderQueue: (@MainActor () -> Void)?

    init(groups: GroupLibrary, library: LibraryStore, now: @escaping () -> Date = Date.init) {
        self.groups = groups
        self.library = library
        self.now = now
    }

    /// Queues through the player, so the planner orders what arrives like anything else added to Up Next.
    /// `reorderQueue` puts Up Next back in plan order after a commit that changed episodes the plan reads.
    func attach(player: PlayerProxy, reorderQueue: (@MainActor () -> Void)? = nil) {
        self.player = player
        self.reorderQueue = reorderQueue
    }

    /// Every successful feed commit, with or without new episodes: a refreshed duration or date can move an episode
    /// out of its group's filters, so Up Next is re-sorted once the live-updates queueing is done.
    func feedCommitted(newEpisodeIDs: [EpisodeID]) {
        queueNewEpisodes(newEpisodeIDs)
        reorderQueue?()
    }

    /// Appends to Up Next the new episodes some live-updates group admits, oldest first so they play in the order
    /// they came out. Episodes already in Up Next or playing are left alone.
    func queueNewEpisodes(_ episodeIDs: [EpisodeID]) {
        guard !episodeIDs.isEmpty, let player else { return }
        let live = groups.groups.filter { $0.liveUpdates && !$0.podcastGUIDs.isEmpty }
        guard !live.isEmpty else { return }
        let date = now()
        var guids: [FeedID: String?] = [:]
        var queued = Set(player.queue.map(\.episodeID))
        if let playing = player.playback.identity?.episodeID { queued.insert(playing) }
        var admitted: [(id: EpisodeID, published: Date?)] = []
        for id in episodeIDs where !queued.contains(id) {
            let guid: String?
            if let known = guids[id.feedID] {
                guid = known
            } else {
                guid = library.podcast(feedID: id.feedID)?.podcastGUID
                guids[id.feedID] = guid
            }
            guard let guid, let episode = library.episode(id: id) else { continue }
            let candidate = GroupCandidate(
                item: id, podcastKey: guid, publicationDate: episode.publicationDate,
                duration: episode.duration, isPlayed: episode.isPlayed, episodeType: episode.episodeType
            )
            if Self.admits(candidate, groups: live, now: date) {
                admitted.append((id, episode.publicationDate))
                queued.insert(id)
            }
        }
        guard !admitted.isEmpty else { return }
        let ordered = admitted.enumerated().sorted { lhs, rhs in
            let (left, right) = (lhs.element.published ?? .distantFuture, rhs.element.published ?? .distantFuture)
            return left == right ? lhs.offset < rhs.offset : left < right
        }
        player.addToQueue(ordered.map { $0.element.id })
        Diagnostics.log(.feeds, "live updates queued \(ordered.count)")
    }

    /// Whether some group with live updates holds the candidate's podcast and admits the episode.
    static func admits(_ candidate: GroupCandidate<EpisodeID>, groups: [PodcastGroup], now: Date) -> Bool {
        groups.contains { group in
            group.liveUpdates && group.podcastGUIDs.contains(candidate.podcastKey)
                && GroupRules.admits(candidate, rules: group.rules, now: now)
        }
    }

    /// Feeds of the followed podcasts that belong to a group that keeps its latest episodes on Apple Watch, for
    /// the companion catalog. Sorted, so the catalog's digest only changes when the set does.
    static func keptFeedIDs(groups: [PodcastGroup], podcasts: [StoredPodcast]) -> [FeedID] {
        let kept = Set(groups.filter(\.keepsOnWatch).flatMap(\.podcastGUIDs))
        guard !kept.isEmpty else { return [] }
        return CompanionCatalog.normalized(podcasts.filter { kept.contains($0.podcastGUID) }.map(\.feedID))
    }
}
