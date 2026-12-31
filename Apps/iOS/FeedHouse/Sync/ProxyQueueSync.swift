import CryptoKit
import FeedHouseCore
import Foundation
import Observation

protocol ProxyQueueTransport: Sendable {
    func feedhouseQueue(device: String) async throws -> ProxyQueue
    func feedhousePostQueue(_ post: ProxyQueuePost) async throws -> ProxyQueueAnswer
}

/// Keeps Up Next in step with the FeedHouse server's web player. This phone owns the order: it posts whole snapshots,
/// and replays the web player's edits through the listener's own actions, so the Up Next plan has its say. Edits are
/// always fetched and applied before a snapshot is posted. One device per account owns Up Next; another one only
/// watches until the listener takes it over.
@MainActor @Observable
final class ProxyQueueSync {
    /// Nil until the server has answered.
    private(set) var isOwner: Bool?
    private(set) var isTakingOver = false
    private(set) var takeoverFailed = false

    private struct Link {
        var transport: any ProxyQueueTransport
        let device: String
        let generation: UUID
        var syncsGroups: Bool
    }

    /// What a snapshot is made of. The session it comes from is published whole with every position saved, so a
    /// change is one only when this differs.
    private struct Watched: Equatable {
        let queue: [EpisodeID]
        let groups: [PodcastGroup]
        let plan: [UUID]
        let lineups: [UUID: [EpisodeID]]
    }

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let controller: PlaybackController
    @ObservationIgnored private let stateStore: GPodderStateStore
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let firstBackoff: TimeInterval
    @ObservationIgnored private let now: GPodderClock
    @ObservationIgnored private var groups: GroupLibrary?
    @ObservationIgnored private var planner: UpNextPlanner?
    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var poll: Task<Void, Never>?
    @ObservationIgnored private var debounced: Task<Void, Never>?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var runID = 0
    /// A cancelled run on its way out; the next one starts after it.
    @ObservationIgnored private var retiring: Task<Void, Never>?
    /// Something asked for a pass since the last one began.
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var observation = 0
    @ObservationIgnored private var lastWatched: Watched?
    /// The newest op replayed in this run of the app, which the saved state trails while the queue isn't on disk.
    @ObservationIgnored private var replayed: (epoch: String, id: Int)?
    /// The server refused the sign-in: nothing is asked again until the account changes or the listener syncs, as a
    /// server locks an account out after a few refusals.
    @ObservationIgnored private var needsSignIn = false
    @ObservationIgnored private var failureCount = 0
    @ObservationIgnored private var retryAt: Date?
    /// A snapshot the server hasn't taken: in the background nothing else would try again.
    @ObservationIgnored private var hasUnposted = false
    @ObservationIgnored private var retry: Task<Void, Never>?

    private static let snapshotLimit = 500

    init(
        library: LibraryStore, controller: PlaybackController, stateStore: GPodderStateStore,
        debounce: Duration = .seconds(3), pollInterval: Duration = .seconds(30), firstBackoff: TimeInterval = 30,
        now: @escaping GPodderClock = Date.init
    ) {
        self.firstBackoff = firstBackoff
        self.library = library
        self.controller = controller
        self.stateStore = stateStore
        self.debounce = debounce
        self.pollInterval = pollInterval
        self.now = now
    }

    /// The groups and the plan the web player shows and edits.
    func attach(groups: GroupLibrary, planner: UpNextPlanner) {
        self.groups = groups
        self.planner = planner
    }

    /// The account's server syncs Up Next, and the groups with it when `syncsGroups`. Calling it again for the same
    /// account only updates how it is reached.
    func connect(_ transport: any ProxyQueueTransport, device: String, generation: UUID, syncsGroups: Bool) {
        if let link, link.generation == generation {
            // Unlocking the phone can bring a new client with the same credentials, so what the server refused or
            // asked to wait for still stands.
            self.link?.syncsGroups = syncsGroups
            self.link?.transport = transport
            return
        }
        disconnect()
        link = Link(transport: transport, device: device, generation: generation, syncsGroups: syncsGroups)
        lastWatched = watched()
        observeUpNext(observation)
        startPolling()
    }

    func disconnect() {
        link = nil
        observation &+= 1
        poll?.cancel()
        poll = nil
        cancel()
        clearFailures()
        hasUnposted = false
        replayed = nil
        lastWatched = nil
        if isOwner != nil { isOwner = nil }
        if takeoverFailed { takeoverFailed = false }
    }

    /// Stops a pass under way; the next one picks up where the saved state left off.
    func cancel() {
        debounced?.cancel()
        debounced = nil
        retry?.cancel()
        retry = nil
        isStale = false
        guard let running else { return }
        running.cancel()
        retiring = running
        self.running = nil
    }

    /// The app is in the foreground: the web player's edits are fetched now and every `pollInterval`.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active { return startPolling() }
        poll?.cancel()
        poll = nil
        if let retryAt { scheduleRetry(at: retryAt) }
    }

    /// The listener makes this phone the one whose Up Next the web player shows.
    func takeOver() async {
        guard link != nil, !isTakingOver else { return }
        isTakingOver = true
        takeoverFailed = false
        await sync(manual: true)
        isTakingOver = false
        takeoverFailed = isOwner != true
    }

    /// Fetches and applies the web player's edits, then posts Up Next if it changed. A call during a pass makes
    /// that pass run once more, so nothing that changed meanwhile waits. After a failure nothing is asked until the
    /// back-off ends, unless the listener asked (`manual`).
    func sync(manual: Bool = false) async {
        if manual { clearFailures() }
        guard link != nil, mayAsk else { return }
        isStale = true
        if running == nil {
            runID &+= 1
            let id = runID
            let previous = retiring
            retiring = nil
            running = Task { @MainActor [weak self] in
                await previous?.value
                while let self, !Task.isCancelled, self.isStale, self.link != nil, self.mayAsk {
                    self.isStale = false
                    await self.pass()
                }
                if let self, self.runID == id, !Task.isCancelled { self.running = nil }
            }
        }
        await running?.value
    }

    private func startPolling() {
        guard isActive, link != nil, poll == nil else { return }
        let interval = pollInterval
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.sync()
                try? await Task.sleep(for: interval)
            }
        }
    }

    // MARK: Changes on this phone

    private func watched() -> Watched {
        let syncsGroups = link?.syncsGroups == true
        return Watched(
            queue: library.session.queue, groups: syncsGroups ? groups?.groups ?? [] : [],
            plan: syncsGroups ? groups?.plan.groupIDs ?? [] : [],
            lineups: syncsGroups ? planner?.lineupHeads ?? [:] : [:]
        )
    }

    private func observeUpNext(_ registered: Int) {
        withObservationTracking {
            _ = watched()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observation == registered else { return }
                self.observeUpNext(registered)
                let current = self.watched()
                guard current != self.lastWatched else { return }
                self.lastWatched = current
                self.scheduleSync()
            }
        }
    }

    private func scheduleSync() {
        guard debounced == nil else { return }
        let delay = debounce
        debounced = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.debounced = nil
            await self.sync()
        }
    }

    // MARK: Failures

    private var mayAsk: Bool { !needsSignIn && retryAt.map { $0 <= now() } ?? true }

    private func clearFailures() {
        needsSignIn = false
        failureCount = 0
        retryAt = nil
    }

    private func recordFailure(_ error: any Error) {
        if case GPodderError.authentication = error {
            needsSignIn = true
            return
        }
        failureCount += 1
        // At most five minutes, so Up Next is live again soon after the server is.
        let backoff = min(300, firstBackoff * pow(2, Double(min(7, failureCount - 1))))
        var next = now().addingTimeInterval(backoff)
        if case GPodderError.retryAfter(_, let date) = error { next = max(next, date) }
        retryAt = next
        scheduleRetry(at: next)
    }

    /// Polling retries in the foreground; in the background a snapshot that wasn't taken gets its own retry.
    private func scheduleRetry(at date: Date) {
        retry?.cancel()
        retry = nil
        guard hasUnposted, !isActive else { return }
        let delay = max(0, date.timeIntervalSince(now()))
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retry = nil
            await self.sync()
        }
    }

    // MARK: One pass

    /// Failures aren't shown, as with every proxy extra: a later pass starts from the saved state.
    private func pass() async {
        guard let link, canReadGroups else { return }
        do {
            try await exchange(link)
            if isCurrent(link) { clearFailures() }
        } catch GPodderError.http(409) {
            // Another device took Up Next over since the fetch.
            guard isCurrent(link) else { return }
            clearFailures()
            isOwner = false
        } catch {
            guard isCurrent(link), !Task.isCancelled, !(error is CancellationError) else { return }
            recordFailure(error)
        }
    }

    private func isCurrent(_ link: Link) -> Bool { self.link?.generation == link.generation }

    /// Groups that can't be read look like no groups: nothing is replayed on them or told to the server then.
    private var canReadGroups: Bool { groups?.groupsAreReadOnly != true }

    private func exchange(_ link: Link) async throws {
        let remote = try await link.transport.feedhouseQueue(device: link.device)
        var state = await stateStore.queueState(for: link.generation)
        guard isCurrent(link) else { return }
        var takeover = isTakingOver && !remote.owner
        if !takeover, isOwner != remote.owner { isOwner = remote.owner }
        guard remote.owner || takeover else {
            // What the server holds is another device's now, so a later takeover posts whatever is here.
            guard state.postedDigest != nil else { return }
            state.postedDigest = nil
            await stateStore.saveQueueState(state)
            return
        }
        // The queue is free again after another device had it: posting takes it, changed or not.
        if remote.claimed == false { state.postedDigest = nil }
        try await apply(remote.ops, epoch: remote.epoch, state: &state, link: link)
        // The answer can carry edits made since the fetch; a few rounds settle them, the next pass takes the rest.
        for _ in 0..<3 {
            guard isCurrent(link), canReadGroups else { return }
            let shared = link.syncsGroups ? groupSnapshot() : nil
            var post = ProxyQueuePost(
                device: link.device, epoch: state.epoch, applied: state.applied, episodes: snapshot(),
                groups: shared?.groups, plan: shared?.plan
            )
            // This snapshot covers every change up to here, the replayed edits' own included.
            lastWatched = watched()
            let digest = try Self.digest(post)
            guard takeover || digest != state.postedDigest else {
                hasUnposted = false
                return
            }
            if takeover { post.takeover = true }
            hasUnposted = true
            let answer = try await link.transport.feedhousePostQueue(post)
            hasUnposted = false
            guard isCurrent(link) else { return }
            takeover = false
            if isOwner != true { isOwner = true }
            state.postedDigest = digest
            await stateStore.saveQueueState(state)
            guard !answer.ops.isEmpty || answer.epoch != state.epoch else { return }
            try await apply(answer.ops, epoch: answer.epoch, state: &state, link: link)
        }
    }

    /// Replays the edits not seen yet, oldest first, and records them only once the changed queue is on disk: a crash
    /// in between replays the batch, which ends in the same queue. When the disk write fails, `replayed` keeps this
    /// run from replaying them over what the listener does next.
    private func apply(
        _ ops: [ProxyQueueOp], epoch: String, state: inout ProxyQueueState, link: Link
    ) async throws {
        guard isCurrent(link), canReadGroups else { throw CancellationError() }
        let before = state
        if state.epoch != epoch {
            state.epoch = epoch
            state.applied = 0
            state.postedDigest = nil
        }
        if replayed?.epoch != epoch { replayed = nil }
        let seen = max(state.applied, replayed?.id ?? 0)
        let fresh = ops.filter { $0.id > seen }.sorted { $0.id < $1.id }
        for op in fresh { replay(op) }
        let newest = fresh.last?.id ?? seen
        if newest > state.applied {
            replayed = (epoch, newest)
            try await controller.flushPersistence()
            // The planner follows a change a moment later; the snapshot that comes next needs the outcome now.
            planner?.reconcile()
            planner?.refresh()
            state.applied = newest
        }
        if state != before { await stateStore.saveQueueState(state) }
    }

    // MARK: Edits from the web player

    /// An edit of an episode, podcast or group this library doesn't have, or of a kind this version doesn't know,
    /// changes nothing.
    private func replay(_ op: ProxyQueueOp) {
        if op.op == "plan" {
            planner?.setPlanGroups((op.groups ?? []).compactMap(UUID.init(uuidString:)))
        } else if op.op.hasPrefix("group.") {
            replayGroupEdit(op)
        } else {
            replayEpisodeEdit(op)
        }
    }

    private func replayGroupEdit(_ op: ProxyQueueOp) {
        guard let groups, let id = op.group.flatMap(UUID.init(uuidString:)) else { return }
        let name = op.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch op.op {
        case "group.create":
            guard !name.isEmpty, groups.group(id: id) == nil else { return }
            groups.createGroup(id: id, name: name, podcastGUIDs: (op.podcasts ?? []).compactMap(podcastGUID))
        case "group.rename":
            guard !name.isEmpty else { return }
            groups.update(id) { $0.name = name }
        case "group.delete": groups.deleteGroup(id)
        case "group.add":
            if let guid = op.feed.flatMap(podcastGUID) { groups.addPodcast(guid, to: id) }
        case "group.remove":
            guard let guid = op.feed.flatMap(podcastGUID) else { return }
            groups.update(id) { $0.podcastGUIDs.removeAll { $0 == guid } }
        default: break
        }
    }

    private func podcastGUID(_ feed: String) -> String? {
        URL(string: feed).flatMap(library.podcast(url:))?.podcastGUID
    }

    private func replayEpisodeEdit(_ op: ProxyQueueOp) {
        guard let episode = episode(feed: op.feed, guid: op.guid), episode != controller.currentEpisodeID else {
            return
        }
        switch op.op {
        case "next": controller.playNext(episode)
        case "append": controller.addToQueue(episode)
        case "remove" where op.reason == "played": controller.removePlayedElsewhere(episode)
        case "remove": controller.removeQueue(episode)
        case "move":
            guard let before = op.before else { return controller.moveQueue(episode, before: nil) }
            guard let target = self.episode(feed: before.feed, guid: before.guid) else { return }
            controller.moveQueue(episode, before: target)
        default: break
        }
    }

    private func episode(feed: String?, guid: String?) -> EpisodeID? {
        guard let feed, let guid else { return nil }
        // Up Next can hold an episode of a podcast that isn't followed, which a search by feed doesn't find.
        if let queued = controller.upcoming.first(where: {
            $0.guid == guid && library.storedPodcast(feedID: $0.feedID)?.effectiveURL.absoluteString == feed
        }) { return queued }
        guard let url = URL(string: feed), let podcast = library.podcast(url: url) else { return nil }
        let id = EpisodeID(feedID: podcast.feedID, guid: guid)
        return library.episode(id: id) == nil ? nil : id
    }

    // MARK: The snapshot

    /// Up Next in play order, without the playing episode.
    private func snapshot() -> [ProxyQueueEpisode] {
        let upcoming = controller.upcoming
        let layout = link?.syncsGroups == true ? planner?.layout(upcoming: upcoming) : nil
        return Array(upcoming.lazy.compactMap { self.row($0, group: layout?.groupID(for: $0)) }
            .prefix(Self.snapshotLimit))
    }

    /// The podcast's feed as the connected server knows it. Nil for a show only another proxy has: what is left of
    /// its address is a web page.
    private static func feedAddress(_ podcast: StoredPodcast) -> String? {
        let url = podcast.effectiveURL
        guard ProxiedFeedURL.original(of: url) != nil
            || (podcast.provider == nil && ProxiedFeedURL.portable(url) != nil) else { return nil }
        return url.absoluteString
    }

    private func row(_ id: EpisodeID, group: UUID? = nil) -> ProxyQueueEpisode? {
        guard let podcast = library.storedPodcast(feedID: id.feedID), let episode = library.episode(id: id),
              let feed = Self.feedAddress(podcast),
              let enclosure = ProxiedFeedURL.rebased(episode.enclosureURL, onto: podcast.effectiveURL) else {
            return nil
        }
        return ProxyQueueEpisode(
            feed: feed, guid: id.guid,
            enclosure: enclosure.absoluteString, group: group.map(Self.wireID)
        )
    }

    /// Every group in library order, from what the planner already worked out for the app's own lists.
    private func groupSnapshot() -> (groups: [ProxyGroup], plan: ProxyPlan)? {
        guard let groups, let planner else { return nil }
        let feeds = Dictionary(
            library.podcasts.compactMap { podcast in
                Self.feedAddress(podcast).map { (podcast.podcastGUID, $0) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let shared = groups.groups.map { group in
            let summary = planner.summaries[group.id]
            return ProxyGroup(
                id: Self.wireID(group.id), name: group.name, pinned: group.isPinned,
                podcasts: group.podcastGUIDs.compactMap { feeds[$0] },
                lineup: (planner.lineupHeads[group.id] ?? []).compactMap { row($0) },
                count: summary?.count ?? 0, remaining: Int((summary?.remaining ?? 0).rounded())
            )
        }
        return (shared, ProxyPlan(groups: groups.plan.groupIDs.map(Self.wireID)))
    }

    private static func wireID(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// What makes a snapshot worth posting. The time left in a group moves with every position saved and every
    /// promotion found, so it travels with other changes only.
    private static func digest(_ post: ProxyQueuePost) throws -> String {
        var compared = post
        compared.groups = post.groups?.map { group in
            var group = group
            group.remaining = 0
            return group
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data: try encoder.encode(compared)).map { String(format: "%02x", $0) }.joined()
    }
}
