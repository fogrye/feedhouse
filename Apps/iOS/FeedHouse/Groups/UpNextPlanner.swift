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

/// Up Next and the plan's records of it, taken before the listener removes rows, for Undo.
struct UpNextSnapshot: Equatable { let upcoming: [EpisodeID]; let plan: UpNextPlan }

/// How Up Next divides up while a plan is active: the episodes the listener placed next, then each plan group's
/// episodes, then everything else. Without a plan everything is `rest`.
struct UpNextLayout: Equatable {
    /// "Playing Next": episodes placed next, latest first. Empty without a plan.
    let head: [EpisodeID]
    let sections: [PlanLayout<UUID, EpisodeID>.Section]
    /// Everything the plan doesn't claim: the listener's entries (and catch-up rows) in queue order, then Everything
    /// else's automatic entries in its rules' order. Without a plan this is all of Up Next.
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
    /// The start of every group's lineup, recomputed with `summaries`, for the FeedHouse server's web player.
    private(set) var lineupHeads: [UUID: [EpisodeID]] = [:]
    private static let lineupHeadLimit = 50
    /// The plan group the playing episode comes from, for the mini player's "from <Group>".
    private(set) var playingFromGroupName: String?
    /// The same group's ID, for attributing listening time to it.
    private(set) var playingFromGroupID: UUID?

    private let groups: GroupLibrary
    private let library: LibraryStore
    /// What skipped and sped-up promotions take off the lengths Up Next shows.
    let savings: SectionSavings?
    private let now: () -> Date
    @ObservationIgnored private weak var player: PlayerProxy?
    @ObservationIgnored private weak var controller: PlaybackController?
    /// Each `refresh` supersedes the observation it registered before, so a stale registration does nothing.
    @ObservationIgnored private var trackingGeneration = 0
    @ObservationIgnored private var podcastTrackingGeneration = 0
    /// True while `reconcile` runs: its own queue and plan writes call back into the planner.
    @ObservationIgnored private var isReconciling = false
    @ObservationIgnored private var reconcileScheduled = false
    /// Where each catch-up's row last sat in Up Next.
    @ObservationIgnored private var catchUpRowIndexes: [FeedID: Int] = [:]
    /// The listener's episode that last went back to the top of Up Next, which a catch-up row doesn't jump ahead of.
    @ObservationIgnored private var returnedEntry: EpisodeID?
    /// The podcasts followed at the last reconcile; nil before the first, which only learns them.
    @ObservationIgnored private var knownFollowedFeeds: Set<FeedID>?

    init(
        groups: GroupLibrary, library: LibraryStore, savings: SectionSavings? = nil,
        now: @escaping () -> Date = Date.init
    ) {
        self.groups = groups
        self.library = library
        self.savings = savings
        self.now = now
    }

    /// Wires the planner to the player: the controller keeps Up Next in plan order, and re-sorts it whenever the
    /// groups or the plan change. The queue restored at launch is sorted right away.
    func attach(player: PlayerProxy, controller: PlaybackController) {
        self.player = player
        self.controller = controller
        controller.queueOrdering = self
        groups.onPlanOrGroupsChanged = { [weak self, weak controller] in
            controller?.reorderQueue()
            self?.setNeedsReconcile()
        }
        controller.reorderQueue()
        controller.pruneQueueHead()
        // A plan from before owners were recorded: the episode restored as playing counts as started from Up Next,
        // as it did before, so leaving it puts it back.
        if groups.planPredatesOwners, let current = library.session.current {
            playingStarted(current, fromUpNext: true)
        }
        refresh()
        reorderWhenFollowedPodcastsChange()
        setNeedsReconcile()
    }

    // MARK: Cached reads

    /// Recomputes `summaries` and `playingFromGroupName` now, and again whenever anything they read changes. The
    /// recomputation runs after the change has landed (a main-actor hop), once for a burst of changes.
    func refresh() {
        trackingGeneration += 1
        let generation = trackingGeneration
        let (derived, queued) = withObservationTracking {
            (derive(), savings == nil ? [] : queuedEpisodes().compactMap { library.episode(id: $0) })
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.trackingGeneration == generation else { return }
                self.refresh()
            }
        }
        if derived.summaries != summaries { summaries = derived.summaries }
        if derived.lineupHeads != lineupHeads { lineupHeads = derived.lineupHeads }
        if derived.playingFromGroupName != playingFromGroupName { playingFromGroupName = derived.playingFromGroupName }
        if derived.playingFromGroupID != playingFromGroupID { playingFromGroupID = derived.playingFromGroupID }
        savings?.prepare(queued)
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
                self.setNeedsReconcile()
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

    /// How long `episode` plays from its start, without what its promotions save; nil when its length is unknown.
    func listeningDuration(of episode: StoredEpisode) -> TimeInterval? {
        guard let duration = episode.duration, duration.isFinite, duration > 0 else { return nil }
        return max(0, duration - (savings?.timeSaved(in: episode, from: 0) ?? 0))
    }

    /// Time left in `episodes`: each one's known duration less its progress and what its promotions ahead save.
    func remainingDuration(of episodes: [EpisodeID]) -> TimeInterval {
        episodes.reduce(0) { total, id in
            guard let episode = library.episode(id: id), let duration = episode.duration, duration.isFinite else {
                return total
            }
            let saved = savings?.timeSaved(in: episode, from: episode.progress) ?? 0
            return total + max(0, duration - episode.progress - saved)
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

    /// Takes the group out of the plan. The episodes it brought stay in Up Next as the listener's own.
    func removeFromPlan(_ groupID: UUID) {
        var plan = groups.plan
        plan.groupIDs.removeAll { $0 == groupID }
        releaseEpisodes(of: [groupID], in: &plan)
        groups.setPlan(plan)
        reconcile()
    }

    /// Deselects every group, keeping the Then choice. The episodes they brought stay in Up Next as the listener's
    /// own, in the order they had. Returns the plan it replaced, for Undo; `nil` when there was none.
    @discardableResult
    func clearPlan() -> UpNextPlan? {
        let previous = groups.plan
        var plan = previous
        plan.groupIDs = []
        releaseEpisodes(of: Set(previous.groupIDs), in: &plan)
        groups.setPlan(plan)
        reconcile()
        return previous.groupIDs.isEmpty ? nil : previous
    }

    /// Makes `ids` the plan's groups, in that order, as selecting and deselecting them one by one would: a group that
    /// joins queues what it would play, one that leaves hands its episodes to the listener. Unknown groups are left out.
    func setPlanGroups(_ ids: [UUID]) {
        var seen = Set<UUID>()
        let wanted = ids.filter { groups.group(id: $0) != nil && seen.insert($0).inserted }
        var plan = groups.plan
        let current = plan.groupIDs
        guard wanted != current else { return }
        releaseEpisodes(of: Set(current).subtracting(wanted), in: &plan)
        let lineups = wanted.filter { !current.contains($0) }.flatMap { lineup(for: $0) }
        plan.groupIDs = wanted
        groups.setPlan(plan)
        queueAutomatically(lineups)
        reconcile()
    }

    /// Hands what `groupIDs` hold in Up Next, and the playing episode they own, to the listener: deselecting a group
    /// stops it bringing episodes without emptying Up Next. Reads the layout of the plan before it changes.
    private func releaseEpisodes(of groupIDs: Set<UUID>, in plan: inout UpNextPlan) {
        var released = Set(layout(upcoming: queuedEpisodes()).sections
            .filter { groupIDs.contains($0.groupID) }.flatMap(\.items))
        if let playing = plan.playing, playing.owner == .automatic, let group = playingFromGroupID,
           groupIDs.contains(group) {
            plan.playing?.owner = .listener
            released.insert(playing.episodeID)
        }
        guard !released.isEmpty else { return }
        plan.automaticEpisodeIDs.removeAll { released.contains($0) }
    }

    /// Puts back the groups, head and leading episodes a cleared plan had, and the episodes it had brought: a group
    /// episode that was started or played isn't new, so no source would bring it again. Whatever no source wants
    /// after all leaves with the reconcile.
    func restorePlan(_ plan: UpNextPlan) {
        var restored = groups.plan
        restored.groupIDs = plan.groupIDs
        restored.headEpisodeIDs = plan.headEpisodeIDs
        restored.interruptedEpisodeIDs = plan.interruptedEpisodeIDs
        // Episodes the clear handed to the listener are the groups' again.
        let queued = Set(queuedEpisodes())
        var recorded = Set(restored.automaticEpisodeIDs)
        for id in plan.automaticEpisodeIDs where queued.contains(id) && recorded.insert(id).inserted {
            restored.automaticEpisodeIDs.append(id)
        }
        groups.setPlan(restored)
        let current = player?.playback.identity?.episodeID
        queueAutomatically(plan.automaticEpisodeIDs.filter { $0 != current && library.episode(id: $0) != nil })
        reconcile()
    }

    /// Up Next and the plan's records of it, taken before the listener removes rows, for Undo.
    func snapshotUpNext() -> UpNextSnapshot {
        UpNextSnapshot(upcoming: queuedEpisodes(), plan: groups.plan)
    }

    /// Puts back the rows a removal took, where they were and with who owned them. Rows queued since follow them.
    func restoreUpNext(_ snapshot: UpNextSnapshot) {
        let current = player?.playback.identity?.episodeID
        let restored = snapshot.upcoming.filter { $0 != current && library.episode(id: $0) != nil }
        let merged = restored + queuedEpisodes().filter { !restored.contains($0) }
        controller?.restoreUpcoming(merged)
        // The queue goes first: `queueChanged` prunes records of episodes that aren't queued.
        var plan = groups.plan
        var kept = Set(queuedEpisodes())
        if let current { kept.insert(current) }
        plan.headEpisodeIDs = snapshot.plan.headEpisodeIDs.filter { kept.contains($0) }
        plan.interruptedEpisodeIDs = snapshot.plan.interruptedEpisodeIDs.filter { kept.contains($0) }
        plan.automaticEpisodeIDs = snapshot.plan.automaticEpisodeIDs.filter { kept.contains($0) }
        plan.removedEpisodeIDs = snapshot.plan.removedEpisodeIDs
        plan.catchUps = snapshot.plan.catchUps
        groups.setPlan(plan)
        controller?.reorderQueue()
        reconcile()
    }

    func setAfterPlan(_ after: AfterPlan) {
        var plan = groups.plan
        plan.afterPlan = after
        groups.setPlan(plan)
        reconcile()
    }

    /// The rules Everything else plays by; what they no longer admit leaves Up Next.
    func setEverythingElseRules(_ rules: GroupPlaybackRules) {
        var plan = groups.plan
        plan.everythingElseRules = rules
        groups.setPlan(plan)
        reconcile()
    }

    /// When a catch-up on `feedID` would start: the oldest episode of the unbroken run of unlistened ones at the
    /// podcast's top. A podcast never listened to starts at its oldest episode. `nil` when nothing is unlistened.
    func catchUpStart(for feedID: FeedID) -> Date? {
        let newestFirst = RecentEpisodeRules.newestFirst(Array(library.episodes(inFeed: feedID)))
        let unlistened = newestFirst.prefix { !RecentEpisodeRules.isListened($0.element) }
        return unlistened.last.map { $0.element.publicationDate ?? .distantPast }
    }

    /// Catches up on a podcast: one row in Up Next, the oldest unplayed episode published since `start`, refilled as
    /// it plays, is marked played or skipped. Replaces an earlier catch-up on the same podcast, and takes the
    /// podcast's automatic episodes out of Up Next: it contributes only its row.
    func startCatchUp(feedID: FeedID, from start: Date) {
        var plan = groups.plan
        let row = plan.catchUps.first { $0.feedID == feedID }?.episodeID
        plan.catchUps.removeAll { $0.feedID == feedID }
        plan.catchUps.append(PodcastCatchUp(feedID: feedID, start: start, episodeID: row, remaining: 0))
        groups.setPlan(plan)
        reconcile()
    }

    // MARK: QueueOrdering

    func order(_ upcoming: [EpisodeID], playing: EpisodeID?) -> [EpisodeID] {
        let plan = groups.plan
        let hasSources = !plan.groupIDs.isEmpty
            || (plan.afterPlan == .playEverythingElse && !plan.automaticEpisodeIDs.isEmpty)
        guard hasSources, upcoming.count > 1 else { return upcoming }
        return layout(upcoming: upcoming, playing: playing).ordered
    }

    func placedNext(_ episodeID: EpisodeID) {
        var plan = groups.plan
        guard !plan.groupIDs.isEmpty else { return }
        let queued = Set(queuedEpisodes())
        plan.headEpisodeIDs = [episodeID] + plan.headEpisodeIDs.filter { $0 != episodeID && queued.contains($0) }
        plan.interruptedEpisodeIDs.removeAll { $0 == episodeID }
        groups.setPlan(plan)
    }

    /// The listener is about to place `episodeID` at the front (Play Next): from now on it is theirs, so no source
    /// takes it back, and the queue's ordering keeps it ahead of the automatic entries.
    func willPlaceNext(_ episodeID: EpisodeID) {
        var plan = groups.plan
        plan.automaticEpisodeIDs.removeAll { $0 == episodeID }
        plan.interruptedEpisodeIDs.removeAll { $0 == episodeID }
        if plan != groups.plan { groups.setPlan(plan) }
    }

    func playingStarted(_ episodeID: EpisodeID, fromUpNext: Bool) {
        var plan = groups.plan
        plan.playing = fromUpNext ? UpNextPlaying(episodeID: episodeID, owner: owner(of: episodeID, in: plan)) : nil
        if plan != groups.plan { groups.setPlan(plan) }
    }

    func keepsInterrupted(_ episodeID: EpisodeID) -> Bool {
        var plan = groups.plan
        // An outside pick leaves Up Next: only an episode started from there goes back.
        guard let playing = plan.playing, playing.episodeID == episodeID else { return false }
        plan.playing = nil
        // It leaves the head either way: the head is only for Play Next.
        plan.headEpisodeIDs.removeAll { $0 == episodeID }
        plan.interruptedEpisodeIDs.removeAll { $0 == episodeID }
        switch playing.owner {
        case .listener:
            // Back to the top: ahead of the sections when there is a plan, first in the queue otherwise.
            if !plan.groupIDs.isEmpty { plan.headEpisodeIDs.insert(episodeID, at: 0) }
            returnedEntry = episodeID
        case .automatic:
            // A source's episode is unfinished business of that source: it goes back and leads it.
            if !plan.automaticEpisodeIDs.contains(episodeID) { plan.automaticEpisodeIDs.append(episodeID) }
            plan.interruptedEpisodeIDs.insert(episodeID, at: 0)
        case .catchUp:
            break
        }
        if plan != groups.plan { groups.setPlan(plan) }
        return true
    }

    func queueChanged(current: EpisodeID?, upcoming: [EpisodeID]) {
        let plan = groups.plan
        // Where each catch-up's row sits, so its successor can take the place when the row plays or is marked played.
        for catchUp in plan.catchUps {
            if let row = catchUp.episodeID, let index = upcoming.firstIndex(of: row) {
                catchUpRowIndexes[catchUp.feedID] = index
            }
        }
        if let returned = returnedEntry, !upcoming.contains(returned) { returnedEntry = nil }
        let queued = Set(upcoming)
        var pruned = plan
        pruned.headEpisodeIDs = plan.headEpisodeIDs.filter { $0 == current || queued.contains($0) }
        pruned.interruptedEpisodeIDs = plan.interruptedEpisodeIDs.filter { $0 == current || queued.contains($0) }
        pruned.automaticEpisodeIDs = plan.automaticEpisodeIDs.filter { $0 == current || queued.contains($0) }
        if pruned.playing?.episodeID != current { pruned.playing = nil }
        if pruned != plan { groups.setPlan(pruned) }
        setNeedsReconcile()
    }

    func listenerRemoved(_ episodeIDs: [EpisodeID]) {
        var plan = groups.plan
        // A removal is remembered when a source could bring the episode back: one of its own, or a new episode it
        // wants, even if the listener queued it themselves. The reconcile forgets what stops being new.
        let automatic = Set(plan.automaticEpisodeIDs)
        var seen = Set(plan.removedEpisodeIDs)
        for id in episodeIDs
        where (automatic.contains(id) || library.feedSummaries[id.feedID]?.unlistenedRecent.contains(id) == true)
            && seen.insert(id).inserted {
            plan.removedEpisodeIDs.append(id)
        }
        // Removing a catch-up's row stops the catch-up.
        let removed = Set(episodeIDs)
        plan.catchUps.removeAll { catchUp in catchUp.episodeID.map(removed.contains) ?? false }
        if plan != groups.plan { groups.setPlan(plan) }
    }

    func playedElsewhere(_ episodeID: EpisodeID) {
        var plan = groups.plan
        guard !plan.removedEpisodeIDs.contains(episodeID) else { return }
        // Until its position arrives the episode still looks new, and a source would bring it back.
        plan.removedEpisodeIDs.append(episodeID)
        groups.setPlan(plan)
    }

    func skipped(_ episodeID: EpisodeID) {
        var plan = groups.plan
        guard let playing = plan.playing, playing.episodeID == episodeID,
              !plan.removedEpisodeIDs.contains(episodeID) else { return }
        // Skipped from Up Next, whoever's entry it was: it isn't brought back, and a catch-up's row moves on.
        plan.removedEpisodeIDs.append(episodeID)
        groups.setPlan(plan)
    }

    func listeningChanged() {
        setNeedsReconcile()
    }

    /// The episodes a source brought to Up Next, recorded as automatic so the listener's own stay apart from them.
    /// The queue changes first: `queueChanged` prunes records of episodes that aren't queued yet.
    func queueAutomatically(_ episodeIDs: [EpisodeID]) {
        guard let player else { return }
        let queued = Set(queuedEpisodes())
        let additions = episodeIDs.filter { !queued.contains($0) }
        guard !additions.isEmpty else { return }
        player.addToQueue(additions)
        let nowQueued = Set(queuedEpisodes())
        var plan = groups.plan
        var recorded = Set(plan.automaticEpisodeIDs)
        for id in additions where nowQueued.contains(id) && recorded.insert(id).inserted {
            plan.automaticEpisodeIDs.append(id)
        }
        if plan != groups.plan { groups.setPlan(plan) }
    }

    private func owner(of episodeID: EpisodeID, in plan: UpNextPlan) -> UpNextOwner {
        if let catchUp = plan.catchUps.first(where: { $0.episodeID == episodeID }) { return .catchUp(catchUp.feedID) }
        return plan.automaticEpisodeIDs.contains(episodeID) ? .automatic : .listener
    }

    // MARK: Reconciling

    /// Reconciles once the change that asked for it has landed; a burst of changes reconciles once. Pending
    /// playback writes land first: an episode that just ended isn't played in the library until its checkpoint is
    /// written, and would look new.
    func setNeedsReconcile() {
        guard !reconcileScheduled else { return }
        reconcileScheduled = true
        Task { @MainActor [weak self] in
            try? await self?.controller?.flushPersistence()
            if let library = self?.library { await library.flushPersistence() }
            self?.reconcileScheduled = false
            self?.reconcile()
        }
    }

    /// Every successful feed commit, with or without new episodes: a refreshed duration or date can move an episode
    /// out of its group's filters, and new episodes are what the sources bring.
    func feedCommitted() {
        controller?.reorderQueue()
        setNeedsReconcile()
    }

    /// Brings Up Next in line with its sources: automatic entries no source wants any more leave, and every new
    /// episode a source wants joins, oldest first. Each catch-up keeps its one row. The listener's own entries are
    /// never touched. Runs after anything a source reads changes, and writes only what differs.
    func reconcile() {
        // While the stored groups can't be read the list is empty, not known: every group episode would look unwanted.
        guard !isReconciling, !groups.groupsAreReadOnly, let player else { return }
        isReconciling = true
        defer { isReconciling = false }
        recordFollowedEpisodes()
        let plan = groups.plan
        let planned = plan.groupIDs.compactMap { groups.group(id: $0) }
        guard !planned.isEmpty || plan.afterPlan == .playEverythingElse || !plan.automaticEpisodeIDs.isEmpty
                || !plan.removedEpisodeIDs.isEmpty || !plan.catchUps.isEmpty else {
            controller?.reorderQueue()
            return
        }
        let followed = Followed(library.podcasts)
        let date = now()
        let playing = player.playback.identity?.episodeID
        let summaries = library.feedSummaries
        let catchUps = refillCatchUps(plan: plan, playing: playing, player: player)
        // What the sources judge: the catch-ups as they stand after the pass, so one that just ended frees its podcast.
        var working = plan
        working.catchUps = catchUps.records
        let queued = Set(queuedEpisodes())

        // A catch-up's row was automatic before the catch-up took it over: it is the row's now, not a source's.
        let unwanted = working.automaticEpisodeIDs.filter {
            queued.contains($0) && !catchUps.rows.contains($0) && !isWanted(
                $0, planned: planned, plan: working, followed: followed, summaries: summaries, date: date
            )
        }
        // A removed episode stays out while it is still new (or its podcast is being caught up on); once it isn't,
        // or the listener queued it again, the record is forgotten.
        let catchUpFeeds = Set(catchUps.records.map(\.feedID))
        let removed = working.removedEpisodeIDs.filter { id in
            id != playing && !queued.contains(id) && library.episode(id: id)?.isPlayed == false
                && (summaries[id.feedID]?.unlistenedRecent.contains(id) == true || catchUpFeeds.contains(id.feedID))
        }
        // What a podcast had when it was followed is forgotten the same way, once it stops being new.
        working.followedEpisodeIDs = working.followedEpisodeIDs.filter { id in
            library.episode(id: id)?.isPlayed == false && summaries[id.feedID]?.unlistenedRecent.contains(id) == true
        }
        let blocked = Set(removed)
        var additions: [(id: EpisodeID, published: Date?)] = []
        for podcast in library.podcasts {
            guard let summary = summaries[podcast.feedID] else { continue }
            for id in summary.unlistenedRecent where id != playing && !queued.contains(id) && !blocked.contains(id) {
                guard isWanted(
                    id, planned: planned, plan: working, followed: followed, summaries: summaries, date: date
                ) else { continue }
                additions.append((id, library.episode(id: id)?.publicationDate))
            }
        }
        let added = additions.enumerated().sorted { lhs, rhs in
            let (left, right) = (lhs.element.published ?? .distantFuture, rhs.element.published ?? .distantFuture)
            return left == right ? lhs.offset < rhs.offset : left < right
        }.map(\.element.id)

        if !unwanted.isEmpty { player.withdrawFromQueue(Set(unwanted)) }
        if !added.isEmpty { player.addToQueue(added) }
        // The queue's changes pruned the plan's records; read it again before recording what arrived.
        var updated = groups.plan
        let nowQueued = Set(queuedEpisodes())
        let withdrawn = Set(unwanted)
        var automatic = updated.automaticEpisodeIDs.filter { !withdrawn.contains($0) && !catchUps.rows.contains($0) }
        var recorded = Set(automatic)
        for id in added where nowQueued.contains(id) && recorded.insert(id).inserted { automatic.append(id) }
        updated.automaticEpisodeIDs = automatic
        updated.removedEpisodeIDs = removed
        updated.followedEpisodeIDs = working.followedEpisodeIDs
        updated.catchUps = catchUps.records
        if updated != groups.plan { groups.setPlan(updated) }
        controller?.reorderQueue()
        let finalQueue = queuedEpisodes()
        for catchUp in catchUps.records {
            if let row = catchUp.episodeID, let index = finalQueue.firstIndex(of: row) {
                catchUpRowIndexes[catchUp.feedID] = index
            }
        }
        if !unwanted.isEmpty || !added.isEmpty {
            Diagnostics.log(.feeds, "up next took back \(unwanted.count), brought \(added.count)")
        }
    }

    /// Remembers what a newly followed podcast already had (`UpNextPlan.followedEpisodeIDs`), so following it doesn't
    /// put episodes in Up Next. The first pass after launch only learns which podcasts are followed.
    private func recordFollowedEpisodes() {
        let followedFeeds = Set(library.podcasts.map(\.feedID))
        defer { knownFollowedFeeds = followedFeeds }
        guard let known = knownFollowedFeeds else { return }
        let newlyFollowed = followedFeeds.subtracting(known)
        guard !newlyFollowed.isEmpty else { return }
        var plan = groups.plan
        var seen = Set(plan.followedEpisodeIDs)
        let summaries = library.feedSummaries
        for feedID in newlyFollowed {
            for id in summaries[feedID]?.unlistenedRecent ?? [] where seen.insert(id).inserted {
                plan.followedEpisodeIDs.append(id)
            }
        }
        if plan != groups.plan { groups.setPlan(plan) }
    }

    /// One pass over the catch-ups: each keeps one row in Up Next, the oldest unplayed episode published since its
    /// start, and ends once nothing is left to play. Returns the records as they now stand, and the episodes that are
    /// rows, which no source owns.
    private func refillCatchUps(
        plan: UpNextPlan, playing: EpisodeID?, player: PlayerProxy
    ) -> (records: [PodcastCatchUp], rows: Set<EpisodeID>) {
        let removed = Set(plan.removedEpisodeIDs)
        var records: [PodcastCatchUp] = []
        var rows = Set<EpisodeID>()
        for var catchUp in plan.catchUps {
            // A removed episode the listener queued again is theirs again: the catch-up may take it as its row.
            let queued = Set(queuedEpisodes())
            let candidates = library.episodes(inFeed: catchUp.feedID).enumerated().filter { _, episode in
                !episode.isPlayed && (episode.publicationDate ?? .distantPast) >= catchUp.start
                    && (!removed.contains(episode.id) || queued.contains(episode.id)) && episode.id != playing
            }.sorted { lhs, rhs in
                let (left, right) = (lhs.element.publicationDate ?? .distantPast, rhs.element.publicationDate ?? .distantPast)
                return left == right ? lhs.offset < rhs.offset : left < right
            }.map(\.element.id)
            guard let desired = candidates.first else {
                // The playing episode is the last one: the catch-up waits for it to end, or to be interrupted and
                // become the row again. Otherwise it is over.
                if plan.playing?.owner == .catchUp(catchUp.feedID) {
                    catchUp.remaining = 0
                    records.append(catchUp)
                } else if let row = catchUp.episodeID, queued.contains(row) {
                    player.withdrawFromQueue([row])
                }
                continue
            }
            let old = catchUp.episodeID
            if old != desired, let old, queued.contains(old) {
                if queued.contains(desired) {
                    player.withdrawFromQueue([old])
                } else {
                    player.replaceQueueEntry(old, with: desired)
                }
            } else if !queued.contains(desired) {
                // New, or the row left Up Next (it plays, was marked played, or the queue was replaced): it is queued
                // where the row last sat, but never ahead of an episode that just went back to the top.
                player.addToQueue([desired])
                let last = player.queue.count - 1
                if old != nil, var index = catchUpRowIndexes[catchUp.feedID], index < last,
                   player.queue.last?.episodeID == desired {
                    if let returned = returnedEntry, player.queue.first?.episodeID == returned { index = max(index, 1) }
                    if index < last { player.moveQueue(from: last, to: index) }
                }
            }
            catchUp.episodeID = desired
            rows.insert(desired)
            catchUp.remaining = candidates.count - 1
            records.append(catchUp)
        }
        return (records, rows)
    }

    /// Whether a source still wants `id`: the first plan group holding its followed podcast must admit it; a podcast
    /// in no plan group is Everything else's while Up Next plays everything else. A Per podcast limit narrows both to
    /// the podcast's newest few.
    private func isWanted(
        _ id: EpisodeID, planned: [PodcastGroup], plan: UpNextPlan, followed: Followed,
        summaries: [FeedID: FeedEpisodeSummary], date: Date
    ) -> Bool {
        guard !plan.catchUps.contains(where: { $0.feedID == id.feedID }) else { return false }
        guard followed.guidsByFeed[id.feedID] != nil, let episode = library.episode(id: id) else { return false }
        let candidate = Self.candidate(episode, podcastKey: followed.key(for: id.feedID))
        let summary = summaries[id.feedID]
        let holding = planned.filter { $0.podcastGUIDs.contains(candidate.podcastKey) }
        if !holding.isEmpty {
            return holding.contains { group in
                GroupRules.admits(candidate, rules: group.rules, now: date)
                    && Self.isWithinLimit(id, limit: group.rules.filters.perPodcastLimit, summary: summary)
            }
        }
        return plan.afterPlan == .playEverythingElse && !plan.followedEpisodeIDs.contains(id)
            && GroupRules.admits(candidate, rules: plan.everythingElseRules, now: date)
            && Self.isWithinLimit(id, limit: plan.everythingElseRules.filters.perPodcastLimit, summary: summary)
    }

    /// Whether `id` is among the podcast's newest `limit` episodes, played or not; always when there is no limit.
    private static func isWithinLimit(_ id: EpisodeID, limit: Int?, summary: FeedEpisodeSummary?) -> Bool {
        guard let limit else { return true }
        return summary?.newest.prefix(limit).contains(id) == true
    }

    /// The rest of Up Next: the listener's entries (and catch-up rows) in queue order, then Everything else's
    /// automatic entries in its rules' order. Automatic entries are split out under Stop too, so the listener's stay
    /// one movable run. Everything else's turn order follows the Library, rotated to carry on after the playing
    /// episode when it was Everything else's, and to resume with an interrupted one.
    private func orderedRest(
        _ rest: [EpisodeID], playing: EpisodeID?, planned: [PodcastGroup], followed: Followed, date: Date
    ) -> [EpisodeID] {
        let plan = groups.plan
        guard !plan.automaticEpisodeIDs.isEmpty else { return rest }
        let automaticSet = Set(plan.automaticEpisodeIDs)
        var own: [EpisodeID] = []
        var automatic: [EpisodeID] = []
        for id in rest {
            if automaticSet.contains(id) { automatic.append(id) } else { own.append(id) }
        }
        guard plan.afterPlan == .playEverythingElse, !automatic.isEmpty else { return own + automatic }

        var candidates = automatic.map { candidate($0, followed: followed) }
        var leader = plan.interruptedEpisodeIDs.first { $0 != playing && automatic.contains($0) }
        if let playing, plan.playing?.episodeID == playing, plan.playing?.owner == .automatic {
            let playingCandidate = candidate(playing, followed: followed, unplayed: true)
            if Self.owner(of: playingCandidate, in: planned, date: date) == nil {
                candidates.insert(playingCandidate, at: 0)
                leader = playing
            }
        }
        var order = library.podcasts.map(\.podcastGUID)
        if let leader, let start = order.firstIndex(of: followed.key(for: leader.feedID)) {
            order = Array(order[start...] + order[..<start])
        }
        let ordered = GroupRules.ordered(candidates, podcastOrder: order, rules: plan.everythingElseRules, leading: leader)
        return own + ordered.filter { $0 != playing }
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
        // A podcast being caught up on contributes what is queued of it (its row), not its run.
        let catchingUp = Set(groups.plan.catchUps.map(\.feedID))
        for member in members {
            for id in queued[member.feedID] ?? [] { consider(id, podcastKey: member.guid) }
            guard !catchingUp.contains(member.feedID), let summary = library.feedSummaries[member.feedID] else {
                continue
            }
            let limit = group.rules.filters.perPodcastLimit
            for id in summary.unlistenedRecent where Self.isWithinLimit(id, limit: limit, summary: summary) {
                consider(id, podcastKey: member.guid)
            }
            if group.rules.playedEpisodes == .include {
                for id in summary.latest where Self.isWithinLimit(id, limit: limit, summary: summary) {
                    consider(id, podcastKey: member.guid)
                }
            }
        }
        return GroupRules.ordered(candidates, podcastOrder: members.map(\.guid), rules: group.rules)
    }

    /// The inputs of `summaries`, `playingFromGroupName` and `playingFromGroupID`, read under observation tracking
    /// in `refresh`. The name and the ID come from the same owner lookup.
    private func derive() -> (
        summaries: [UUID: GroupPlaySummary], lineupHeads: [UUID: [EpisodeID]],
        playingFromGroupName: String?, playingFromGroupID: UUID?
    ) {
        let followed = Followed(library.podcasts)
        let queued = Self.byFeed(queuedEpisodes())
        let playing = player?.playback.identity?.episodeID
        let date = now()
        var summaries = [UUID: GroupPlaySummary](minimumCapacity: groups.groups.count)
        var lineupHeads = [UUID: [EpisodeID]](minimumCapacity: groups.groups.count)
        for group in groups.groups {
            let episodes = lineup(of: group, followed: followed, queued: queued, playing: playing, date: date)
            lineupHeads[group.id] = Array(episodes.prefix(Self.lineupHeadLimit))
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
        return (summaries, lineupHeads, playingFrom?.name, playingFrom?.id)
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
        guard !planned.isEmpty else {
            guard !plan.automaticEpisodeIDs.isEmpty else { return UpNextLayout(head: [], sections: [], rest: upcoming) }
            return UpNextLayout(
                head: [], sections: [],
                rest: orderedRest(
                    upcoming, playing: playing, planned: planned, followed: Followed(library.podcasts), date: now()
                )
            )
        }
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
        guard let playing else {
            return UpNextLayout(
                head: head, sections: laidOut.sections,
                rest: orderedRest(laidOut.rest, playing: nil, planned: planned, followed: followed, date: date)
            )
        }
        return UpNextLayout(
            head: head,
            sections: laidOut.sections.map { section in
                PlanLayout<UUID, EpisodeID>.Section(groupID: section.groupID, items: section.items.filter { $0 != playing })
            },
            rest: orderedRest(
                laidOut.rest.filter { $0 != playing }, playing: playing, planned: planned, followed: followed, date: date
            )
        )
    }

    /// Sets the plan to `ids`, queues the group's lineup, then reconciles. The plan goes first, so Up Next is already
    /// in the new plan's order when the episodes arrive.
    private func enter(_ ids: [UUID], queueing groupID: UUID) {
        let lineup = lineup(for: groupID)
        commit(ids)
        queueAutomatically(lineup)
        reconcile()
    }

    /// Sets the plan's groups. The rest of the plan stays: the Then choice, Everything else's rules and what the
    /// listener has done to Up Next. With no groups the head goes (`GroupLibrary` forgets it).
    private func commit(_ ids: [UUID]) {
        var plan = groups.plan
        plan.groupIDs = ids
        groups.setPlan(plan)
    }
}
