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
    private var lastFeeds: [URL] = []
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
                library: library, defaultsKey: pendingKey, restoring: false, activeEpisode: activeEpisode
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
            library: library, defaultsKey: pendingKey, restoring: true, activeEpisode: activeEpisode
        )
    }

    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onCommand = { [weak self] command in
            guard let self else { return CompanionReply(snapshot: nil, error: "Player unavailable.") }
            return await self.execute(command)
        }
        session.onActivated = { [weak self] in self?.export() }
        library.onCompanionListeningChanged = { [weak self] change in
            guard change.origin != .companion else { return }
            self?.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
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

    private func observeLibrary() {
        withObservationTracking {
            _ = library.snapshot.podcasts
            _ = library.snapshot.episodes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLibrary()
                self.exportFeedsIfChanged()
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
        case .select(let id):
            guard library.episode(id: id) != nil else {
                return CompanionReply(snapshot: snapshot(), error: "Episode is not in the iPhone library.")
            }
            player.playEpisode(id)
        case .setRate(let rate):
            guard CompanionPlaybackRate.isValid(rate) else {
                return CompanionReply(snapshot: snapshot(), error: "Unsupported playback speed.")
            }
            player.setRate(rate)
        }
        publishObserved(force: true)
        if let error = player.actionError {
            return CompanionReply(snapshot: snapshot(), error: String(describing: error))
        }
        return CompanionReply(snapshot: snapshot(), error: nil)
    }

    private func export() {
        session.publish(snapshot())
        exportFeedsIfChanged(force: true)
        inbox.export(to: session)
    }

    private func exportFeedsIfChanged(force: Bool = false) {
        let feeds = library.snapshot.podcasts.map(\.requestedURL)
        guard force || feeds != lastFeeds else { return }
        lastFeeds = feeds
        session.transferFeeds(feeds)
    }

    private func enqueue(_ updates: [CompanionListeningUpdate]) {
        inbox.enqueue(updates)
        Task { await inbox.apply() }
    }
}

#endif
