import FeedHouseCore
import Foundation
import Observation

/// What a group would play now, for the Library, Home and Up Next screens: how many episodes, how long they run,
/// and whose episode comes first.
struct GroupPlaySummary: Equatable, Sendable {
    let count: Int
    let remaining: TimeInterval
    let nextPodcastTitle: String?
}

/// How Up Next divides up while a plan is active: the episodes the listener placed next, then each plan group's
/// episodes, then everything else. Without a plan everything is `rest`.
struct UpNextLayout: Equatable {
    /// "Playing Next": episodes placed next, latest first. Empty without a plan.
    let head: [EpisodeID]
    let sections: [PlanLayout<UUID, EpisodeID>.Section]
    let rest: [EpisodeID]
    private let owners: [EpisodeID: UUID]

    init(head: [EpisodeID], sections: [PlanLayout<UUID, EpisodeID>.Section], rest: [EpisodeID]) {
        self.head = head
        self.sections = sections
        self.rest = rest
        var owners = [EpisodeID: UUID]()
        for section in sections {
            for item in section.items where owners[item] == nil { owners[item] = section.groupID }
        }
        self.owners = owners
    }

    static let empty = UpNextLayout(head: [], sections: [], rest: [])

    /// Up Next in the order it plays.
    var ordered: [EpisodeID] { head + sections.flatMap(\.items) + rest }

    /// The plan group `episodeID` belongs to; nil for head and rest episodes.
    func groupID(for episodeID: EpisodeID) -> UUID? { owners[episodeID] }
}

/// Turns groups and the Up Next plan into what plays: a group's lineup, the plan's layout of Up Next, and the order
/// the player keeps the queue in. Layouts and lineups are computed on demand from small inputs (the followed
/// podcasts' summaries and the queue), so nothing scans the episode table. What the Library, Home and the mini
/// player show (`summaries`, `playingFromGroupName`) is derived once per change of its inputs, cached here, and
/// assigned only when it differs, so those screens never recompute lineups in `body`.
@MainActor @Observable
final class UpNextPlanner: QueueOrdering {
    /// Every group's lineup summary; recomputed when the groups, plan, queue, playing episode or the episodes
    /// involved change.
    private(set) var summaries: [UUID: GroupPlaySummary] = [:]
    /// The plan group the playing episode comes from, for the mini player's "from <Group>".
    private(set) var playingFromGroupName: String?
    /// The same group's ID, for attributing listening time to it.
    private(set) var playingFromGroupID: UUID?

    private let groups: GroupLibrary
    private let library: LibraryStore
    private let now: () -> Date
    @ObservationIgnored private weak var player: PlayerProxy?
    @ObservationIgnored private weak var controller: PlaybackController?
    /// Each `refresh` supersedes the observation it registered before, so a stale registration does nothing.
    @ObservationIgnored private var trackingGeneration = 0
    @ObservationIgnored private var podcastTrackingGeneration = 0

    init(groups: GroupLibrary, library: LibraryStore, now: @escaping () -> Date = Date.init) {
        self.groups = groups
        self.library = library
        self.now = now
    }

    /// Wires the planner to the player: the controller keeps Up Next in plan order, and re-sorts it whenever the
    /// groups or the plan change. The queue restored at launch is sorted right away.
    func attach(player: PlayerProxy, controller: PlaybackController) {
        self.player = player
        self.controller = controller
        controller.queueOrdering = self
        groups.onPlanOrGroupsChanged = { [weak controller] in controller?.reorderQueue() }
        controller.reorderQueue()
        controller.pruneQueueHead()
        refresh()
        reorderWhenFollowedPodcastsChange()
    }

    // MARK: Cached reads

    /// Recomputes `summaries` and `playingFromGroupName` now, and again whenever anything they read changes. The
    /// recomputation runs after the change has landed (a main-actor hop), once for a burst of changes.
    func refresh() {
        trackingGeneration += 1
        let generation = trackingGeneration
        let derived = withObservationTracking {
            derive()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.trackingGeneration == generation else { return }
                self.refresh()
            }
        }
        if derived.summaries != summaries { summaries = derived.summaries }
        if derived.playingFromGroupName != playingFromGroupName { playingFromGroupName = derived.playingFromGroupName }
        if derived.playingFromGroupID != playingFromGroupID { playingFromGroupID = derived.playingFromGroupID }
    }

    /// A podcast followed or unfollowed changes which groups its queued episodes belong to, so Up Next is put back
    /// in plan order once the change has landed.
    private func reorderWhenFollowedPodcastsChange() {
        podcastTrackingGeneration += 1
        let generation = podcastTrackingGeneration
        withObservationTracking {
            _ = library.podcasts
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.podcastTrackingGeneration == generation else { return }
                self.controller?.reorderQueue()
                self.reorderWhenFollowedPodcastsChange()
            }
        }
    }

    // MARK: Reads

    /// The episodes `groupID` would play now, in the order it plays them; empty for an unknown group. For tap time
    /// and Group Detail; lists of groups read `summaries`.
    func lineup(for groupID: UUID) -> [EpisodeID] {
        guard let group = groups.group(id: groupID) else { return [] }
        return lineup(
            of: group, followed: Followed(library.podcasts), queued: Self.byFeed(queuedEpisodes()),
            playing: player?.playback.identity?.episodeID, date: now()
        )
    }

    /// How Up Next divides among the plan's head and groups. The playing episode takes part in the ordering, as it
    /// does in the queue itself, but is left out of the result, so what a screen shows is the order the player
    /// plays in. For Up Next and the player's queue; nothing else should call this from a view body.
    func layout(upcoming: [EpisodeID]) -> UpNextLayout {
        layout(upcoming: upcoming, playing: player?.playback.identity?.episodeID)
    }

    /// Time left in `episodes`: each one's known duration less its progress.
    func remainingDuration(of episodes: [EpisodeID]) -> TimeInterval {
        episodes.reduce(0) { total, id in
            guard let episode = library.episode(id: id), let duration = episode.duration, duration.isFinite else {
                return total
            }
            return total + max(0, duration - episode.progress)
        }
    }

    func planPosition(of groupID: UUID) -> Int? {
        groups.plan.groupIDs.firstIndex(of: groupID)
    }

    // MARK: Actions

    func togglePlan(_ groupID: UUID) {
        if planPosition(of: groupID) == nil { addToPlan(groupID) } else { removeFromPlan(groupID) }
    }

    /// Adds the group after the plan's last one and queues what it would play.
    func addToPlan(_ groupID: UUID) {
        guard groups.group(id: groupID) != nil else { return }
        var ids = groups.plan.groupIDs
        if !ids.contains(groupID) { ids.append(groupID) }
        enter(ids, queueing: groupID)
    }

    /// Puts the group first in the plan, whether or not it was in it, and queues what it would play.
    func playFirst(_ groupID: UUID) {
        guard groups.group(id: groupID) != nil else { return }
        enter([groupID] + groups.plan.groupIDs.filter { $0 != groupID }, queueing: groupID)
    }

    /// Plays the group first: it leads the plan and its first episode starts.
    func playNow(_ groupID: UUID) {
        playFirst(groupID)
        guard let player, let first = lineup(for: groupID).first else { return }
        if player.queue.contains(where: { $0.episodeID == first }) {
            player.playQueued(first)
        } else {
            player.playEpisode(first)
        }
    }

    /// Leaves the group's episodes in Up Next.
    func removeFromPlan(_ groupID: UUID) {
        commit(groups.plan.groupIDs.filter { $0 != groupID })
    }

    /// Leaves every episode in Up Next. Returns the plan it replaced, for Undo; `nil` when there was none.
    @discardableResult
    func clearPlan() -> UpNextPlan? {
        let previous = groups.plan
        commit([])
        return previous.groupIDs.isEmpty ? nil : previous
    }

    /// Puts back a plan `clearPlan()` replaced. Clearing left its groups' episodes in Up Next, so nothing is queued;
    /// Up Next returns to the plan's order.
    func restorePlan(_ plan: UpNextPlan) {
        groups.setPlan(plan)
    }

    func setAfterPlan(_ after: AfterPlan) {
        var plan = groups.plan
        plan.afterPlan = after
        groups.setPlan(plan)
    }

    // MARK: QueueOrdering

    func order(_ upcoming: [EpisodeID], playing: EpisodeID?) -> [EpisodeID] {
        guard !groups.plan.groupIDs.isEmpty, upcoming.count > 1 else { return upcoming }
        return layout(upcoming: upcoming, playing: playing).ordered
    }

    func stopsBefore(_ next: EpisodeID, upcoming: [EpisodeID], playing: EpisodeID?) -> Bool {
        let plan = groups.plan
        guard !plan.groupIDs.isEmpty, plan.afterPlan == .stop else { return false }
        let laidOut = layout(upcoming: upcoming, playing: playing)
        return !laidOut.head.contains(next) && laidOut.groupID(for: next) == nil
    }

    func placedNext(_ episodeID: EpisodeID) {
        var plan = groups.plan
        guard !plan.groupIDs.isEmpty else { return }
        let queued = Set(queuedEpisodes())
        plan.headEpisodeIDs = [episodeID] + plan.headEpisodeIDs.filter { $0 != episodeID && queued.contains($0) }
        plan.interruptedEpisodeIDs.removeAll { $0 == episodeID }
        groups.setPlan(plan)
    }

    func keepsInterrupted(_ episodeID: EpisodeID) -> Bool {
        var plan = groups.plan
        let planned = plan.groupIDs.compactMap { groups.group(id: $0) }
        guard !planned.isEmpty else { return true }
        let owner = Self.owner(
            of: candidate(episodeID, followed: Followed(library.podcasts)), in: planned, date: now()
        )
        // It leaves the head either way: the head is only for Play Next.
        plan.headEpisodeIDs.removeAll { $0 == episodeID }
        plan.interruptedEpisodeIDs.removeAll { $0 == episodeID }
        // A plan group's episode is unfinished business of that group, even its last one: it goes back and leads it.
        // Any other leads the rest, which plays only when the plan plays everything else.
        if owner != nil { plan.interruptedEpisodeIDs.insert(episodeID, at: 0) }
        if plan != groups.plan { groups.setPlan(plan) }
        return owner != nil || plan.afterPlan == .playEverythingElse
    }

    func queueChanged(current: EpisodeID?, upcoming: [EpisodeID]) {
        let plan = groups.plan
        guard !plan.headEpisodeIDs.isEmpty || !plan.interruptedEpisodeIDs.isEmpty else { return }
        let queued = Set(upcoming)
        var pruned = plan
        pruned.headEpisodeIDs = plan.headEpisodeIDs.filter { $0 == current || queued.contains($0) }
        pruned.interruptedEpisodeIDs = plan.interruptedEpisodeIDs.filter { $0 == current || queued.contains($0) }
        guard pruned != plan else { return }
        groups.setPlan(pruned)
    }

    // MARK: Internals

    /// The followed podcasts, indexed once for a whole computation.
    private struct Followed {
        let feedsByGUID: [String: FeedID]
        let guidsByFeed: [FeedID: String]
        let titlesByFeed: [FeedID: String]

        init(_ podcasts: [StoredPodcast]) {
            var feeds = [String: FeedID](minimumCapacity: podcasts.count)
            var guids = [FeedID: String](minimumCapacity: podcasts.count)
            var titles = [FeedID: String](minimumCapacity: podcasts.count)
            for podcast in podcasts {
                if feeds[podcast.podcastGUID] == nil { feeds[podcast.podcastGUID] = podcast.feedID }
                if guids[podcast.feedID] == nil { guids[podcast.feedID] = podcast.podcastGUID }
                titles[podcast.feedID] = podcast.title
            }
            feedsByGUID = feeds
            guidsByFeed = guids
            titlesByFeed = titles
        }

        /// The key a queued episode's podcast goes by; a podcast no longer followed belongs to no group.
        func key(for feedID: FeedID) -> String {
            guidsByFeed[feedID] ?? "feed:\(feedID.rawValue)"
        }
    }

    private struct Member {
        let guid: String
        let feedID: FeedID
    }

    private func queuedEpisodes() -> [EpisodeID] {
        player?.queue.map(\.episodeID) ?? []
    }

    private static func byFeed(_ episodes: [EpisodeID]) -> [FeedID: [EpisodeID]] {
        Dictionary(grouping: episodes, by: \.feedID)
    }

    /// The group's followed podcasts, in the group's podcast order.
    private static func members(of group: PodcastGroup, followed: Followed) -> [Member] {
        var seen = Set<String>()
        return group.podcastGUIDs.compactMap { guid in
            guard let feedID = followed.feedsByGUID[guid], seen.insert(guid).inserted else { return nil }
            return Member(guid: guid, feedID: feedID)
        }
    }

    /// `unplayed` judges the episode as if it hadn't been played: the playing episode keeps its group (and so its
    /// turn in the rotation) after it has just ended.
    private func candidate(
        _ id: EpisodeID, followed: Followed, unplayed: Bool = false
    ) -> GroupCandidate<EpisodeID> {
        let key = followed.key(for: id.feedID)
        guard let episode = library.episode(id: id) else {
            return GroupCandidate(
                item: id, podcastKey: key, publicationDate: nil, duration: nil, isPlayed: false, episodeType: nil
            )
        }
        return Self.candidate(episode, podcastKey: key, unplayed: unplayed)
    }

    private static func candidate(
        _ episode: StoredEpisode, podcastKey: String, unplayed: Bool = false
    ) -> GroupCandidate<EpisodeID> {
        GroupCandidate(
            item: episode.id, podcastKey: podcastKey, publicationDate: episode.publicationDate,
            duration: episode.duration, isPlayed: unplayed ? false : episode.isPlayed, episodeType: episode.episodeType
        )
    }

    private func lineup(
        of group: PodcastGroup, followed: Followed, queued: [FeedID: [EpisodeID]], playing: EpisodeID?, date: Date
    ) -> [EpisodeID] {
        var seen = Set<EpisodeID>()
        var candidates: [GroupCandidate<EpisodeID>] = []
        func consider(_ id: EpisodeID, podcastKey: String) {
            guard id != playing, seen.insert(id).inserted,
                  let episode = library.episode(id: id) else { return }
            let candidate = Self.candidate(episode, podcastKey: podcastKey)
            if GroupRules.admits(candidate, rules: group.rules, now: date) { candidates.append(candidate) }
        }
        let members = Self.members(of: group, followed: followed)
        for member in members {
            for id in queued[member.feedID] ?? [] { consider(id, podcastKey: member.guid) }
            guard let summary = library.feedSummaries[member.feedID] else { continue }
            for id in summary.unlistenedRecent { consider(id, podcastKey: member.guid) }
            if group.rules.playedEpisodes == .include {
                for id in summary.latest { consider(id, podcastKey: member.guid) }
            }
        }
        return GroupRules.ordered(candidates, podcastOrder: members.map(\.guid), rules: group.rules)
    }

    /// The inputs of `summaries`, `playingFromGroupName` and `playingFromGroupID`, read under observation tracking
    /// in `refresh`. The name and the ID come from the same owner lookup.
    private func derive() -> (
        summaries: [UUID: GroupPlaySummary], playingFromGroupName: String?, playingFromGroupID: UUID?
    ) {
        let followed = Followed(library.podcasts)
        let queued = Self.byFeed(queuedEpisodes())
        let playing = player?.playback.identity?.episodeID
        let date = now()
        var summaries = [UUID: GroupPlaySummary](minimumCapacity: groups.groups.count)
        for group in groups.groups {
            let episodes = lineup(of: group, followed: followed, queued: queued, playing: playing, date: date)
            summaries[group.id] = GroupPlaySummary(
                count: episodes.count,
                remaining: remainingDuration(of: episodes),
                nextPodcastTitle: episodes.first.flatMap { followed.titlesByFeed[$0.feedID] }
            )
        }
        var playingFrom: PodcastGroup?
        if let playing, !groups.plan.groupIDs.isEmpty {
            let planned = groups.plan.groupIDs.compactMap { groups.group(id: $0) }
            let playingCandidate = candidate(playing, followed: followed, unplayed: true)
            playingFrom = Self.owner(of: playingCandidate, in: planned, date: date)
        }
        return (summaries, playingFrom?.name, playingFrom?.id)
    }

    /// The first plan group that holds the candidate's podcast and admits the episode.
    private static func owner(
        of candidate: GroupCandidate<EpisodeID>, in planned: [PodcastGroup], date: Date
    ) -> PodcastGroup? {
        planned.first { group in
            group.podcastGUIDs.contains(candidate.podcastKey)
                && GroupRules.admits(candidate, rules: group.rules, now: date)
        }
    }

    /// `upcoming` laid out over the plan: the head first, then the groups, then the rest. `playing` takes part in
    /// the ordering without being part of the result: its group's podcast order is rotated to start at its podcast,
    /// so a group that takes turns carries on after it instead of starting over with the episodes that remain. A
    /// group whose episode was interrupted (and that isn't the playing one's) leads with that episode the same way.
    private func layout(upcoming: [EpisodeID], playing: EpisodeID?) -> UpNextLayout {
        let plan = groups.plan
        let planned = plan.groupIDs.compactMap { groups.group(id: $0) }
        guard !planned.isEmpty else { return UpNextLayout(head: [], sections: [], rest: upcoming) }
        let upcomingSet = Set(upcoming)
        let head = plan.headEpisodeIDs.filter { upcomingSet.contains($0) && $0 != playing }
        let headSet = Set(head)
        let sequence = head.isEmpty ? upcoming : upcoming.filter { !headSet.contains($0) }
        let followed = Followed(library.podcasts)
        let date = now()

        var orders = planned.map { group in Self.members(of: group, followed: followed).map(\.guid) }
        var candidates: [GroupCandidate<EpisodeID>] = []
        candidates.reserveCapacity(sequence.count + 1)
        // The group a leader belongs to starts its rotation at the leader's podcast: the playing episode's group
        // carries on after it, and a group whose episode was interrupted resumes with it.
        var leaders: [EpisodeID] = []
        var ledGroups = Set<Int>()
        func lead(_ id: EpisodeID, _ candidate: GroupCandidate<EpisodeID>) {
            let key = candidate.podcastKey
            guard let owner = planned.indices.first(where: { index in
                orders[index].contains(key) && GroupRules.admits(candidate, rules: planned[index].rules, now: date)
            }), ledGroups.insert(owner).inserted else { return }
            if let start = orders[owner].firstIndex(of: key) {
                orders[owner] = Array(orders[owner][start...] + orders[owner][..<start])
            }
            leaders.append(id)
        }
        let playingWasPrepended = playing.map { !upcomingSet.contains($0) } ?? false
        if let playing, playingWasPrepended {
            let playingCandidate = candidate(playing, followed: followed, unplayed: true)
            lead(playing, playingCandidate)
            candidates.append(playingCandidate)
        }
        for id in sequence { candidates.append(candidate(id, followed: followed)) }
        if !plan.interruptedEpisodeIDs.isEmpty {
            let queued = Set(sequence)
            for id in plan.interruptedEpisodeIDs where id != playing && queued.contains(id) {
                lead(id, candidate(id, followed: followed))
            }
        }

        let planGroups = planned.indices.map { index in
            PlanGroup(id: planned[index].id, podcastOrder: orders[index], rules: planned[index].rules)
        }
        let laidOut = PlanRules.layout(upcoming: candidates, plan: planGroups, now: date, leading: leaders)
        guard let playing else { return UpNextLayout(head: head, sections: laidOut.sections, rest: laidOut.rest) }
        return UpNextLayout(
            head: head,
            sections: laidOut.sections.map { section in
                PlanLayout<UUID, EpisodeID>.Section(groupID: section.groupID, items: section.items.filter { $0 != playing })
            },
            rest: laidOut.rest.filter { $0 != playing }
        )
    }

    /// Sets the plan to `ids`, then queues the group's lineup. The plan goes first, so Up Next is already in the
    /// new plan's order when the episodes arrive.
    private func enter(_ ids: [UUID], queueing groupID: UUID) {
        let lineup = lineup(for: groupID)
        commit(ids)
        let queued = Set(queuedEpisodes())
        let missing = lineup.filter { !queued.contains($0) }
        if !missing.isEmpty { player?.addToQueue(missing) }
    }

    /// An empty plan forgets its after-the-plan choice and its head: with no groups there is nothing on screen to
    /// show them.
    private func commit(_ ids: [UUID]) {
        var plan = ids.isEmpty ? UpNextPlan() : groups.plan
        plan.groupIDs = ids
        groups.setPlan(plan)
    }
}
