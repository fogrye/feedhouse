#if os(iOS)
import AVFAudio
import Foundation
import FeedHouseCore
import MediaPlayer
import UIKit

@MainActor
final class PhoneCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: PlayerProxy
    private let controller: PlaybackController
    private let inbox: CompanionListeningInbox
    /// The iPhone's copy of the playback session it shares with the Watch.
    private let replica: CompanionSessionReplica
    /// Whether the player was playing (or starting) at the last session observation; a change is a use.
    private var wasPlaying = false
    /// The latest session adoption; adoptions run one after another.
    private var adoptTask: Task<Void, Never>?
    /// The Watch's listening state of its episode, from the last session it sent: what its copy knew when it asks
    /// the iPhone to take over.
    private var watchListening: (episodeID: EpisodeID, state: ListeningState)?
    /// `contentDigest` of the iPhone's current catalog, in every snapshot, so a reachable watch learns of a change
    /// at once. Starts as the digest of the last catalog file the watch received, and follows every catalog cut
    /// since (a file export or a pull's page 0).
    private var catalogDigest = UserDefaults.standard.string(forKey: PhoneCompanion.deliveredCatalogDigestKey)
    /// The episodes in the catalogs the watch has got.
    private var catalogEpisodeIDs: Set<EpisodeID> = []
    /// The pages the watch is pulling, under the generation page 0 returned.
    private var servedCatalog: (generation: UUID, createdAt: Date, digest: String?, keptFeedIDs: [FeedID],
                                pages: [[CompanionCatalog.Feed]])?
    private var catalogTask: Task<Void, Never>?
    private var lastPublished: CompanionRemoteSnapshot?
    private var lastPublishedAt = Date.distantPast
    private var trailingPublish: Task<Void, Never>?
    private var volumeObserver: NSKeyValueObservation?
    private var isStarted = false
    private let systemVolume = SystemVolume()
    /// The last level the volume observer reported. The `outputVolume` getter can lag a change made from the
    /// Watch, so snapshots carry what the observer saw.
    private var outputVolume = Double(AVAudioSession.sharedInstance().outputVolume)
    /// Live packets are at most this far apart; the last state of a burst goes out after the gap.
    private static let minPublishGap: TimeInterval = 0.25
    /// How far the position may be from where the watch extrapolates the last snapshot before another goes out.
    private static let positionTolerance: TimeInterval = 2
    /// `contentDigest` of the last catalog file the watch received.
    private static let deliveredCatalogDigestKey = "FeedHouse.phone.companion.deliveredCatalogDigest"
    /// The feeds of the podcasts in groups that keep their newest episodes on the Watch. Read from the observed
    /// state of groups and followed podcasts, so a change re-cuts the catalog.
    private let keptFeedIDs: @MainActor () -> [FeedID]

    init(
        library: LibraryStore, player: PlayerProxy, controller: PlaybackController,
        keptFeedIDs: @escaping @MainActor () -> [FeedID] = { [] }
    ) {
        self.keptFeedIDs = keptFeedIDs
        let pendingKey = "FeedHouse.phone.companion.pendingListening"
        let sessionKey = "FeedHouse.phone.companion.session"
        let activeEpisode: @MainActor () -> EpisodeID? = { [weak controller] in controller?.activeEpisodeID }
        #if DEBUG
        if ProcessInfo.processInfo.environment["FEEDHOUSE_UI_TESTING"] == "1" &&
            !ProcessInfo.processInfo.arguments.contains("--phone-companion-paired-smoke") {
            session = CompanionSession(testFixture: nil)
            replica = CompanionSessionReplica(defaultsKey: nil, initialChangedAt: Date())
            inbox = CompanionListeningInbox(
                library: library, defaultsKey: pendingKey, restoring: false, keepsMissingEpisodes: true,
                activeEpisode: activeEpisode
            )
            self.library = library
            self.player = player
            self.controller = controller
            return
        }
        #endif
        session = CompanionSession()
        replica = CompanionSessionReplica(defaultsKey: sessionKey, initialChangedAt: Date())
        self.library = library
        self.player = player
        self.controller = controller
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: pendingKey, restoring: true, keepsMissingEpisodes: true,
            activeEpisode: activeEpisode
        )
    }

    /// Runs once, from whichever comes first: app launch (also a background launch WatchConnectivity makes to
    /// deliver a Watch command, which has no scene) or the runtime's start under the UI.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onSession = { [weak self] incoming in
            Task { @MainActor [weak self] in await self?.receive(incoming) }
        }
        session.onCommand = { [weak self] command in
            guard let self else { return CompanionReply(snapshot: nil, error: "Player unavailable.") }
            return await self.execute(command)
        }
        session.onActivated = { [weak self] watchInstalled in self?.export(resend: watchInstalled) }
        session.onCatalogTransferFinished = { digest, delivered in
            let defaults = UserDefaults.standard
            if delivered {
                defaults.set(digest, forKey: Self.deliveredCatalogDigestKey)
            } else if digest == nil || digest == defaults.string(forKey: Self.deliveredCatalogDigestKey) {
                // Lost: the next activation queues it again.
                defaults.removeObject(forKey: Self.deliveredCatalogDigestKey)
            }
        }
        library.onCompanionListeningChanged = { [weak self] change in
            // The watch holds only the catalog's episodes; others reach it with the catalog that adds them.
            guard let self, change.origin != .companion, self.catalogEpisodeIDs.contains(change.episodeID) else { return }
            self.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
        }
        session.start()
        controller.onCompanionClock = { [weak self] in self?.publishObserved() }
        volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let level = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.outputVolume = Double(level)
                self.publishObserved()
            }
        }
        observePlayer()
        observeLibrary()
        observeSession()
        recordSession()
        publishObserved(force: true)
        Task { await inbox.apply() }
    }

    func activate() {
        session.activate()
        publishObserved(force: true)
        Task { await inbox.apply() }
    }

    /// Built from the proxy's projections, so a reply is the state the iPhone's own controls would show, except
    /// the position: the controller's clock, which keeps moving while the app is in the background, where the
    /// proxy's stops. `isPlaying` is true for loading, buffering and playing, so the watch doesn't flip back to
    /// Play while audio starts.
    private func snapshot() -> CompanionRemoteSnapshot {
        let playback = player.playback
        let state: CompanionPlaybackState
        switch playback.state {
        case .idle: state = .idle
        case .loading: state = .loading
        case .buffering: state = .buffering
        case .playing: state = .playing
        case .paused: state = .paused
        case .failed: state = .failed
        }
        return CompanionRemoteSnapshot(
            episodeID: playback.identity?.episodeID,
            title: player.prepared?.title, podcastTitle: player.prepared?.podcastTitle,
            artworkURL: player.prepared?.artworkURL,
            position: controller.projection.clock.position, duration: playback.duration,
            isPlaying: state == .loading || state == .buffering || state == .playing,
            state: state,
            queue: player.queue.map {
                CompanionQueueItem(episodeID: $0.episodeID, title: $0.title, podcastTitle: $0.podcastTitle)
            },
            rate: playback.rate, capturedAt: Date(),
            // Two decimals: finer steps than the watch can draw would only add packets.
            volume: (outputVolume * 100).rounded() / 100,
            session: sharedSession(),
            catalogDigest: catalogDigest
        )
    }

    /// The shared session with this library's listening state of its episode, so the Watch resumes there.
    private func sharedSession() -> CompanionPlaybackSession? {
        guard var shared = replica.session else { return nil }
        shared.listening = shared.episodeID.flatMap { library.episode(id: $0)?.listening }
        return shared
    }

    private func localSession() -> CompanionSessionReplica.Local {
        CompanionSessionReplica.Local(episodeID: player.playback.identity?.episodeID, queue: player.queue.map(\.episodeID))
    }

    /// The player's state and Up Next, not its clock: only those change the shared session.
    private func observeSession() {
        withObservationTracking {
            _ = player.playback
            _ = player.queue
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSession()
                self.recordSession()
            }
        }
    }

    /// Stamps the shared session when the listener changed the episode or Up Next here, or played or paused, and
    /// publishes it: the snapshot observer may have published before this ran.
    private func recordSession() {
        let playing = switch player.playback.state {
        case .loading, .buffering, .playing: true
        case .idle, .paused, .failed: false
        }
        let used = playing != wasPlaying
        wasPlaying = playing
        // An episode carried over from another player was used there, then: newer use of the Watch still wins.
        let date = controller.takeCarryOverDate() ?? Date()
        guard replica.observe(
            localSession(), used: used, holds: { [library] in library.episode(id: $0) != nil }, at: date
        ) != nil
        else { return }
        publishObserved()
    }

    /// The Watch's session: its listening state of its episode merges by its own clock, so the player opens where
    /// the Watch is; when the session is newer and this player isn't playing, its episode and Up Next replace
    /// this player's. Taking them has no suspension point, so no change made here can fall between.
    func receive(_ incoming: CompanionPlaybackSession) async {
        let previous = adoptTask
        let task = Task {
            await previous?.value
            await self.adopt(incoming)
        }
        adoptTask = task
        await task.value
    }

    private func adopt(_ incoming: CompanionPlaybackSession) async {
        if let id = incoming.episodeID, let listening = incoming.listening {
            watchListening = (id, listening)
            if (listening.updatedAt ?? .distantPast) > (library.episode(id: id)?.listening.updatedAt ?? .distantPast) {
                inbox.enqueue([CompanionListeningUpdate(episodeID: id, state: listening)])
                await inbox.apply()
            }
        }
        // A change made here that the observer hasn't recorded yet is newer; record it before comparing.
        recordSession()
        guard replica.isNewer(incoming), controller.activeEpisodeID == nil else { return }
        controller.adoptSession(current: incoming.episodeID, upcoming: incoming.queue, changedAt: incoming.changedAt)
        replica.adopted(incoming, local: localSession())
        Diagnostics.log(.companion, "Took the Watch's session: \(incoming.queue.count) up next, \(CompanionSession.appState)")
        publishObserved(force: true)
    }

    /// Where a takeover from the Watch starts: the Watch's position, unless the Watch's copy of the episode never
    /// reached where this iPhone already is (it missed the iPhone's progress) and it didn't seek since. The Watch's
    /// last session says what its copy knew; without one for this episode, the Watch's position stands.
    private func takeoverStart(_ id: EpisodeID, requested: TimeInterval) -> TimeInterval {
        guard let local = library.episode(id: id)?.listening,
              let known = watchListening, known.episodeID == id,
              known.state.passID == local.passID || known.state.passStartedAt == nil && local.passStartedAt == nil
        else { return requested }
        let incoming = ListeningState(
            passID: known.state.passID, passStartedAt: known.state.passStartedAt,
            position: requested, furthestPosition: max(known.state.furthestPosition, requested),
            updatedAt: known.state.updatedAt, lastLocalSeekAt: known.state.lastLocalSeekAt
        )
        return CompanionListeningRules.resumePosition(local: local, incoming: incoming)
    }

    private func observePlayer() {
        withObservationTracking {
            _ = player.playback
            _ = player.clock
            _ = player.prepared
            _ = player.queue
            _ = player.actionError
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observePlayer()
                self.publishObserved()
                await self.inbox.apply()
            }
        }
    }

    /// Follows, metadata and episode membership; not playback progress, which would rebuild the catalog on
    /// every checkpoint.
    private func observeLibrary() {
        withObservationTracking {
            _ = library.podcasts
            _ = library.recentEpisodeIDs
            _ = keptFeedIDs()
            _ = player.queue
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLibrary()
                self.exportCatalog()
                await self.inbox.apply()
            }
        }
    }

    /// Whether `current` must go out after `last`: any field but the position changed, or the position is
    /// off where the watch extrapolates `last` (it advances the position with the clock while `last` was
    /// playing), as after a seek, a stall or drift. Steady playback sends nothing. The session's listening
    /// state is not a field here: it advances with the periodic checkpoint and rides along with the next
    /// snapshot that goes out for another reason, the pause of a listener included.
    static func shouldPublish(_ current: CompanionRemoteSnapshot, after last: CompanionRemoteSnapshot?) -> Bool {
        guard let last else { return true }
        var previous = last, next = current
        previous.position = 0
        next.position = 0
        previous.capturedAt = nil
        next.capturedAt = nil
        previous.session?.listening = nil
        next.session?.listening = nil
        if previous != next { return true }
        var expected = last.position
        if last.state == .playing, let from = last.capturedAt, let to = current.capturedAt {
            expected += max(0, to.timeIntervalSince(from)) * (last.rate ?? 1)
        }
        return abs(current.position - expected) > positionTolerance
    }

    private func publishObserved(force: Bool = false, explicit: CompanionRemoteSnapshot? = nil) {
        let current = explicit ?? snapshot()
        guard force || Self.shouldPublish(current, after: lastPublished) else { return }
        let gap = Date().timeIntervalSince(lastPublishedAt)
        if gap >= Self.minPublishGap {
            trailingPublish?.cancel()
            trailingPublish = nil
            send(current)
        } else if explicit != nil {
            // The reply's state must not be overtaken by a stale trailing snapshot.
            trailingPublish?.cancel()
            trailingPublish = nil
            send(current)
        } else if trailingPublish == nil {
            trailingPublish = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.minPublishGap - gap))
                guard !Task.isCancelled, let self else { return }
                self.trailingPublish = nil
                self.send(self.snapshot())
            }
        }
    }

    private func send(_ snapshot: CompanionRemoteSnapshot) {
        lastPublished = snapshot
        lastPublishedAt = Date()
        session.publish(snapshot)
    }

    func execute(_ command: CompanionCommand) async -> CompanionReply {
        var adjusted: CompanionRemoteSnapshot?
        switch command {
        case .togglePlayPause:
            if player.playback.state == .failed {
                player.retryPlayback()
            } else {
                player.togglePlayPause()
            }
        case .pause:
            switch player.playback.state {
            case .loading, .buffering, .playing: player.pausePlayback()
            case .idle, .paused, .failed: break
            }
        case .skip(let seconds):
            guard seconds.isFinite, seconds != 0, player.playback.identity != nil else {
                return CompanionReply(snapshot: snapshot(), error: "Nothing is available to skip.")
            }
            let target = max(0, min(
                controller.projection.clock.position + seconds, player.playback.duration ?? .greatestFiniteMagnitude
            ))
            player.seek(to: target)
            var seeked = snapshot()
            seeked.position = target
            adjusted = seeked
        case .takeOverIfIdle(let id, let position):
            switch player.playback.state {
            case .loading, .buffering, .playing:
                return CompanionReply(snapshot: snapshot(), error: nil)
            case .idle, .paused, .failed:
                break
            }
            guard position.isFinite, position >= 0 else {
                return CompanionReply(snapshot: snapshot(), error: "Invalid playback position.")
            }
            guard library.episode(id: id) != nil else {
                return CompanionReply(snapshot: snapshot(), error: "Episode is not in the iPhone library.")
            }
            let start = takeoverStart(id, requested: position)
            if start != position {
                Diagnostics.log(.companion, "Take over kept the iPhone's place: Watch asked for \(Int(position)) s, "
                    + "its copy stopped before the iPhone's \(Int(start)) s")
            }
            player.playEpisode(id, startingAt: start)
            if let failure = await confirmPlaying(id, from: start) { return failure }
        case .select(let id):
            guard library.episode(id: id) != nil else {
                return CompanionReply(snapshot: snapshot(), error: "Episode is not in the iPhone library.")
            }
            player.playEpisode(id)
            if let failure = await confirmStarted(id) { return failure }
        case .setRate(let rate):
            guard CompanionPlaybackRate.isValid(rate) else {
                return CompanionReply(snapshot: snapshot(), error: "Unsupported playback speed.")
            }
            player.setRate(rate)
        case .setVolume(let level):
            guard level.isFinite else { return CompanionReply(snapshot: nil, error: "Invalid volume.") }
            let clamped = min(max(level, 0), 1)
            systemVolume.set(clamped)
            outputVolume = clamped
            // Setting the slider doesn't always fire the volume observer, so the snapshot carries the level now.
            publishObserved()
            return CompanionReply(snapshot: nil, error: nil)
        case .listening(let updates):
            inbox.enqueue(updates)
            await inbox.apply()
            return CompanionReply(snapshot: nil, error: nil)
        case .catalogPage(let generation, let index, let known):
            return await catalogPage(generation: generation, index: index, known: known)
        case .episodes(let feedID, let date, let limit):
            guard let page = try? await library.companionPage(feedID: feedID, before: date, limit: max(1, min(limit, 50)))
            else { return CompanionReply(snapshot: nil, error: "iPhone couldn't read the library.") }
            // A page that is too large for one message loses its descriptions rather than failing.
            let fitted = CompanionCatalog(feeds: CompanionCatalog.pages(page.feeds)[0], complete: false)
            catalogEpisodeIDs.formUnion(fitted.episodeIDs)
            return CompanionReply(snapshot: nil, error: nil, page: fitted)
        }
        // Stamped now rather than by the observer, so the reply already carries this use of the session.
        recordSession()
        if let error = player.actionError {
            publishObserved(force: true)
            return CompanionReply(snapshot: snapshot(), error: String(describing: error))
        }
        publishObserved(force: true, explicit: adjusted)
        return CompanionReply(snapshot: adjusted ?? snapshot(), error: nil)
    }

    /// Nil once the iPhone's player is starting `id`; otherwise the error that sends the watch to local playback.
    private func confirmStarted(_ id: EpisodeID) async -> CompanionReply? {
        for _ in 0..<60 {
            if let error = player.actionError {
                return CompanionReply(snapshot: snapshot(), error: String(describing: error))
            }
            let playback = player.playback
            if playback.identity?.episodeID == id {
                switch playback.state {
                case .loading, .buffering, .playing: return nil
                case .idle, .paused, .failed: break
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return CompanionReply(snapshot: snapshot(), error: "iPhone couldn't start playback.")
    }

    /// A handoff from the Watch: answer only once this player's clock moves past the start, so the Watch stops
    /// (or stays stopped) only for audio that is actually playing here. Otherwise stop again, so this player
    /// can't start after the Watch resumed, and refuse. Waits up to 5 s, within `CompanionSession.commandTimeout`.
    private func confirmPlaying(_ id: EpisodeID, from start: TimeInterval) async -> CompanionReply? {
        for _ in 0..<100 {
            if let error = player.actionError {
                return CompanionReply(snapshot: snapshot(), error: String(describing: error))
            }
            let playback = player.playback
            if playback.identity?.episodeID == id {
                if playback.state == .playing, controller.projection.clock.position > start + 0.2 { return nil }
                if playback.state == .failed { break }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        let playback = player.playback
        Diagnostics.log(.companion, "Take over didn't start: \(playback.state), clock \(Int(start)) → "
            + "\(Int(controller.projection.clock.position)) s, \(CompanionSession.appState)")
        switch playback.state {
        case .loading, .buffering, .playing: player.togglePlayPause()
        case .idle, .paused, .failed: break
        }
        return CompanionReply(snapshot: snapshot(), error: "iPhone didn't start playing.")
    }

    /// Page 0 builds the catalog and keeps its pages for the later ones; a newer catalog replaces the older. Page
    /// 0 asked with the digest this catalog still has answers that nothing changed, and serves no pages.
    private func catalogPage(generation: UUID?, index: Int, known: String?) async -> CompanionReply {
        if generation == nil {
            guard index == 0, let catalog = await cutCatalog() else {
                return CompanionReply(snapshot: nil, error: "iPhone couldn't read the library.")
            }
            // From the whole catalog: a page may lose descriptions.
            let digest = catalog.contentDigest
            noteCatalogDigest(digest)
            catalogEpisodeIDs.formUnion(catalog.episodeIDs)
            if let known, known == digest {
                return CompanionReply(snapshot: nil, error: nil, catalogUnchanged: true)
            }
            servedCatalog = (UUID(), catalog.createdAt, digest, catalog.keptFeedIDs, CompanionCatalog.pages(catalog.feeds))
        }
        guard let served = servedCatalog, generation == nil || served.generation == generation,
              served.pages.indices.contains(index) else {
            return CompanionReply(snapshot: nil, error: "The iPhone catalog changed; sync again.")
        }
        let page = CompanionCatalogPage(
            generation: served.generation, index: index, count: served.pages.count,
            createdAt: served.createdAt, digest: served.digest, keptFeedIDs: served.keptFeedIDs,
            feeds: served.pages[index]
        )
        return CompanionReply(snapshot: nil, error: nil, catalogPage: page)
    }

    /// Snapshots carry the digest of the newest catalog cut; a change goes out at once.
    private func noteCatalogDigest(_ digest: String?) {
        guard digest != catalogDigest else { return }
        catalogDigest = digest
        publishObserved()
    }

    /// The complete catalog as the iPhone holds it now, with the feeds that stay on the Watch.
    private func cutCatalog() async -> CompanionCatalog? {
        guard var catalog = try? await library.companionCatalog(perFeed: 10) else { return nil }
        catalog.keptFeedIDs = CompanionCatalog.normalized(keptFeedIDs())
        return catalog
    }

    /// The watch coming back into reach gets only what changed; a new install gets everything again.
    private func export(resend: Bool) {
        session.publish(snapshot())
        exportCatalog(immediately: true, resend: resend)
    }

    /// Debounced by default: a refresh or a sync changes the library in bursts, and each catalog reads every
    /// followed feed. The catalog file travels only when its content differs from the last one the watch received
    /// (which survives relaunches), unless `resend`, a watch install. The new digest goes out in a snapshot at once,
    /// so a reachable watch pulls the change without waiting for the next activation.
    private func exportCatalog(immediately: Bool = false, resend: Bool = false) {
        catalogTask?.cancel()
        catalogTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .seconds(5)) }
            guard !Task.isCancelled, let self, var catalog = await self.cutCatalog() else { return }
            let digest = catalog.contentDigest
            catalog.digest = digest
            self.noteCatalogDigest(digest)
            // Without a digest the content can't be compared, so it travels.
            let delivered = UserDefaults.standard.string(forKey: Self.deliveredCatalogDigestKey)
            let reason: String? =
                if resend { "watch installed" } else if digest == nil || digest != delivered { "changed" } else { nil }
            // Only a queued transfer counts; otherwise the next change or activation retries.
            if let reason, self.session.transferCatalog(catalog) {
                Diagnostics.log(.companion, "Queued the catalog file (\(reason)): \(catalog.feeds.count) feeds")
            }
            // The watch keeps episodes from earlier catalogs and pages, so they stay in the set.
            self.catalogEpisodeIDs.formUnion(catalog.episodeIDs)
            if immediately { self.inbox.export(to: self.session, only: self.catalogEpisodeIDs) }
        }
    }

    private func enqueue(_ updates: [CompanionListeningUpdate]) {
        inbox.enqueue(updates)
        Task { await inbox.apply() }
    }
}

/// Sets the iPhone's system volume for the Watch's Crown. iOS has no public setter; an `MPVolumeView`'s slider
/// moves the same volume as the side buttons, including with the phone locked.
@MainActor
private final class SystemVolume {
    private let view = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 1, height: 1))

    func set(_ level: Double) {
        guard let slider = view.subviews.lazy.compactMap({ $0 as? UISlider }).first else { return }
        slider.value = Float(level)
    }
}

#endif
