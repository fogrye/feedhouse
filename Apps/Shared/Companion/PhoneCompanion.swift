#if os(iOS)
import Foundation
import PodKnotCore

@MainActor
final class PhoneCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: PlayerProxy
    private let controller: PlaybackController
    private var pending: [CompanionListeningUpdate]
    private var isApplying = false
    private var lastFeeds: [URL] = []
    private var lastPublished: CompanionRemoteSnapshot?
    private var lastPublishedAt = Date.distantPast
    private let pendingKey = "PodKnot.phone.companion.pendingListening"

    init(library: LibraryStore, player: PlayerProxy, controller: PlaybackController) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PODKNOT_UI_TESTING"] == "1" &&
            !ProcessInfo.processInfo.arguments.contains("--phone-companion-paired-smoke") {
            session = CompanionSession(testFixture: nil)
            pending = []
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
        pending = (UserDefaults.standard.data(forKey: pendingKey))
            .flatMap { try? JSONDecoder().decode([CompanionListeningUpdate].self, from: $0) } ?? []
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
        Task { await applyPending() }
    }

    func activate() {
        session.activate()
        publishObserved(force: true)
        Task { await applyPending() }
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
                await self.applyPending()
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
                await self.applyPending()
            }
        }
    }

    private func publishObserved(force: Bool = false) {
        let current = snapshot()
        let structuralChange = lastPublished.map {
            $0.episodeID != current.episodeID || $0.title != current.title ||
                $0.podcastTitle != current.podcastTitle || $0.duration != current.duration ||
                $0.artworkURL != current.artworkURL ||
                $0.isPlaying != current.isPlaying || $0.queue != current.queue || $0.rate != current.rate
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
        let states = library.snapshot.episodes.compactMap { episode -> CompanionListeningUpdate? in
            guard episode.listening.updatedAt != nil else { return nil }
            return .init(episodeID: episode.id, state: episode.listening)
        }
        for start in stride(from: 0, to: states.count, by: 30) {
            session.transferListening(Array(states[start..<min(start + 30, states.count)]))
        }
    }

    private func exportFeedsIfChanged(force: Bool = false) {
        let feeds = library.snapshot.podcasts.map(\.requestedURL)
        guard force || feeds != lastFeeds else { return }
        lastFeeds = feeds
        session.transferFeeds(feeds)
    }

    private func enqueue(_ updates: [CompanionListeningUpdate]) {
        for update in updates where !pending.contains(update) { pending.append(update) }
        persistPending()
        Task { await applyPending() }
    }

    private func persistPending() {
        if pending.isEmpty { UserDefaults.standard.removeObject(forKey: pendingKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: pendingKey) }
    }

    private func applyPending() async {
        guard !isApplying, !pending.isEmpty else { return }
        isApplying = true
        defer { isApplying = false }
        let count = pending.count
        var retained: [CompanionListeningUpdate] = []
        for update in pending.prefix(count) {
            do {
                let applied = try await library.applyCompanionListening(update) { [weak controller] in
                    controller?.activeEpisodeID
                }
                if !applied { retained.append(update) }
            } catch { retained.append(update) }
        }
        pending = retained + Array(pending.dropFirst(count))
        persistPending()
    }
}

#endif
