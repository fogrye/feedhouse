#if os(iOS)
import Foundation
import FeedHouseCore

@MainActor
final class PhoneCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: PlayerProxy
    private let controller: PlaybackController
    private let inbox: CompanionListeningInbox
    /// The content of the catalog the watch last got, and the episodes in it.
    private var lastCatalog: [Podcast]?
    private var catalogEpisodeIDs: Set<EpisodeID> = []
    /// The pages the watch is pulling, under the generation page 0 returned.
    private var servedCatalog: (generation: UUID, createdAt: Date, pages: [[CompanionCatalog.Feed]])?
    private var catalogTask: Task<Void, Never>?
    private var lastPublished: CompanionRemoteSnapshot?
    private var lastPublishedAt = Date.distantPast

    init(library: LibraryStore, player: PlayerProxy, controller: PlaybackController) {
        let pendingKey = "FeedHouse.phone.companion.pendingListening"
        let activeEpisode: @MainActor () -> EpisodeID? = { [weak controller] in controller?.activeEpisodeID }
        #if DEBUG
        if ProcessInfo.processInfo.environment["FEEDHOUSE_UI_TESTING"] == "1" &&
            !ProcessInfo.processInfo.arguments.contains("--phone-companion-paired-smoke") {
            session = CompanionSession(testFixture: nil)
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
        self.library = library
        self.player = player
        self.controller = controller
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: pendingKey, restoring: true, keepsMissingEpisodes: true,
            activeEpisode: activeEpisode
        )
    }

    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onCommand = { [weak self] command in
            guard let self else { return CompanionReply(snapshot: nil, error: "Player unavailable.") }
            return await self.execute(command)
        }
        session.onActivated = { [weak self] isNewSession in self?.export(resend: isNewSession) }
        library.onCompanionListeningChanged = { [weak self] change in
            // The watch holds only the catalog's episodes; others reach it with the catalog that adds them.
            guard let self, change.origin != .companion, self.catalogEpisodeIDs.contains(change.episodeID) else { return }
            self.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
        }
        session.start()
        controller.onCompanionClock = { [weak self] in self?.publishObserved() }
        observePlayer()
        observeLibrary()
        publishObserved(force: true)
        Task { await inbox.apply() }
    }

    func activate() {
        session.activate()
        publishObserved(force: true)
        Task { await inbox.apply() }
    }

    private func snapshot() -> CompanionRemoteSnapshot {
        let projection = controller.projection
        return CompanionRemoteSnapshot(
            episodeID: projection.playback.identity?.episodeID,
            title: projection.prepared?.title, podcastTitle: projection.prepared?.podcastTitle,
            artworkURL: projection.prepared?.artworkURL,
            position: projection.clock.position, duration: projection.playback.duration,
            isPlaying: projection.playback.state == .playing,
            queue: projection.queue.map {
                CompanionQueueItem(episodeID: $0.episodeID, title: $0.title, podcastTitle: $0.podcastTitle)
            },
            rate: projection.playback.rate
        )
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
            _ = player.queue
            _ = player.prepared
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLibrary()
                self.exportCatalog()
                await self.inbox.apply()
            }
        }
    }

    private func publishObserved(force: Bool = false) {
        let current = snapshot()
        // Any field but the position.
        let structuralChange = lastPublished.map {
            var previous = $0, next = current
            previous.position = 0
            next.position = 0
            return previous != next
        } ?? true
        guard force || structuralChange || current != lastPublished &&
            Date().timeIntervalSince(lastPublishedAt) >= 10 else { return }
        lastPublished = current
        lastPublishedAt = Date()
        session.publish(current)
    }

    func execute(_ command: CompanionCommand) async -> CompanionReply {
        switch command {
        case .play:
            player.resumePlayback()
        case .pause:
            controller.pausePlayback()
        case .skip(let seconds):
            let observed = controller.projection
            guard seconds.isFinite, seconds != 0, observed.playback.identity != nil else {
                return CompanionReply(snapshot: snapshot(), error: "Nothing is available to skip.")
            }
            let target = max(0, min(
                observed.clock.position + seconds, observed.playback.duration ?? .greatestFiniteMagnitude
            ))
            player.seek(to: target)
            if player.actionError == nil && abs(target - observed.clock.position) > 0.5 {
                for _ in 0..<20 {
                    if player.actionError != nil || abs(controller.projection.clock.position - target) < 0.5 { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if player.actionError == nil && abs(controller.projection.clock.position - target) >= 0.5 {
                    return CompanionReply(snapshot: snapshot(), error: "iPhone has not confirmed the skip.")
                }
            }
        case .takeOverIfIdle(let id, let position):
            switch controller.projection.playback.state {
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
            player.playEpisode(id, startingAt: position)
            if let failure = await confirmStarted(id) { return failure }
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
        case .listening(let updates):
            inbox.enqueue(updates)
            await inbox.apply()
            return CompanionReply(snapshot: nil, error: nil)
        case .catalogPage(let generation, let index):
            return await catalogPage(generation: generation, index: index)
        case .episodes(let feedID, let date, let limit):
            guard let page = try? await library.companionPage(feedID: feedID, before: date, limit: max(1, min(limit, 50)))
            else { return CompanionReply(snapshot: nil, error: "iPhone couldn't read the library.") }
            // A page that is too large for one message loses its descriptions rather than failing.
            let fitted = CompanionCatalog(feeds: CompanionCatalog.pages(page.feeds)[0], complete: false)
            catalogEpisodeIDs.formUnion(fitted.episodeIDs)
            return CompanionReply(snapshot: nil, error: nil, page: fitted)
        }
        publishObserved(force: true)
        if let error = player.actionError {
            return CompanionReply(snapshot: snapshot(), error: String(describing: error))
        }
        return CompanionReply(snapshot: snapshot(), error: nil)
    }

    /// Nil once the iPhone's player is starting `id`; otherwise the error that sends the watch to local playback.
    private func confirmStarted(_ id: EpisodeID) async -> CompanionReply? {
        for _ in 0..<60 {
            if let error = player.actionError {
                return CompanionReply(snapshot: snapshot(), error: String(describing: error))
            }
            let playback = controller.projection.playback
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

    /// Page 0 builds the catalog and keeps its pages for the later ones; a newer catalog replaces the older.
    private func catalogPage(generation: UUID?, index: Int) async -> CompanionReply {
        if generation == nil {
            guard index == 0, let catalog = try? await library.companionCatalog(perFeed: 10) else {
                return CompanionReply(snapshot: nil, error: "iPhone couldn't read the library.")
            }
            let generation = UUID()
            servedCatalog = (generation, catalog.createdAt, CompanionCatalog.pages(catalog.feeds))
            catalogEpisodeIDs.formUnion(catalog.episodeIDs)
        }
        guard let served = servedCatalog, generation == nil || served.generation == generation,
              served.pages.indices.contains(index) else {
            return CompanionReply(snapshot: nil, error: "The iPhone catalog changed; sync again.")
        }
        let page = CompanionCatalogPage(
            generation: served.generation, index: index, count: served.pages.count,
            createdAt: served.createdAt, feeds: served.pages[index]
        )
        return CompanionReply(snapshot: nil, error: nil, catalogPage: page)
    }

    /// The watch coming back into reach gets only what changed; a new session or install gets everything again.
    private func export(resend: Bool) {
        session.publish(snapshot())
        exportCatalog(immediately: true, resend: resend)
    }

    /// Debounced by default: a refresh or a sync changes the library in bursts, and each catalog reads every
    /// followed feed. The catalog travels only when its content changed, unless `resend`.
    private func exportCatalog(immediately: Bool = false, resend: Bool = false) {
        catalogTask?.cancel()
        catalogTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .seconds(5)) }
            guard !Task.isCancelled, let self,
                  let catalog = try? await self.library.companionCatalog(perFeed: 10) else { return }
            // Only a queued transfer counts as sent; otherwise the next change or activation retries.
            if resend || catalog.contentKey != self.lastCatalog, self.session.transferCatalog(catalog) {
                self.lastCatalog = catalog.contentKey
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

#endif
