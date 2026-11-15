import Foundation
import FeedHouseCore
import Observation
import WidgetKit

/// Keeps the Watch's widget snapshot (`WidgetSnapshotStore`) and the Now Playing and On Watch complications current.
/// The iPhone's now-playing arrives as a complication push, which can wake the app before its library is open, so
/// `start()` installs that handler at launch and the library and player join later through `attach`. A playing
/// Watch player always wins; otherwise the newest of the iPhone's push and the Watch's own last use does. The
/// snapshot is rewritten, and a timeline reloaded, only when what a widget shows changes: a ticking position
/// never counts, because widgets animate from `NowPlaying.startDate/endDate`.
@MainActor
final class WatchWidgetBridge {
    private let session: CompanionSession
    private var library: LibraryStore?
    private var player: WatchPlayer?
    private var written: WidgetSnapshot
    /// The iPhone's latest now-playing; survives a relaunch through the stored snapshot.
    private var phone: WidgetSnapshot.NowPlaying?
    private var hasObservedPlayer = false
    /// The library's upNext and onWatch inputs changed since they were last composed.
    private var libraryDirty = true
    private var sessionKey: SessionKey?

    private struct SessionKey: Equatable {
        let current: EpisodeID?
        let queue: [EpisodeID]
    }
    /// What the Watch's player was doing at the last look: the episode while it plays, nil otherwise.
    private var activityKey: EpisodeID?
    private var lastLocalActivity: Date?
    private var pending: Task<Void, Never>?

    /// A seek or a rate the extrapolated position has drifted from by this much is a change worth a reload.
    private static let positionTolerance: TimeInterval = 3
    private static let debounce: Duration = .milliseconds(300)

    init(session: CompanionSession) {
        self.session = session
        written = WidgetSnapshotStore.read()
        phone = written.nowPlaying?.device == .phone ? written.nowPlaying : nil
    }

    /// Installs the push handler. The session buffers nothing for it, so this runs at launch.
    func start() {
        session.onComplicationNowPlaying = { [weak self] data in self?.receivePhone(data) }
    }

    func attach(library: LibraryStore, player: WatchPlayer) {
        self.library = library
        self.player = player
        observe()
        observeContent()
        observeSession()
        commit()
    }

    // MARK: Inputs

    private func receivePhone(_ data: Data) {
        guard let decoded = try? JSONDecoder().decode(WidgetSnapshot.NowPlaying?.self, from: data) else { return }
        phone = decoded
        commit()
    }

    /// Three trackers, so a playing clock never wakes this: the player's discrete state (its position only while
    /// paused, where a seek is the one thing that moves it), the library's downloads and summaries (always a
    /// change), and the session, which also changes with every position checkpoint and so counts only when the
    /// current episode or Up Next moved.
    private func observe() {
        guard let player else { return }
        withObservationTracking {
            _ = player.isPlaying
            _ = player.episodeID
            _ = player.rate
            if !player.isPlaying { _ = player.position }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observe()
                self.schedule()
            }
        }
    }

    private func observeContent() {
        guard let library else { return }
        withObservationTracking {
            _ = library.downloads
            _ = library.feedSummaries
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeContent()
                self.libraryDirty = true
                self.schedule()
            }
        }
    }

    private func observeSession() {
        guard let library else { return }
        withObservationTracking {
            _ = library.session
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let library = self.library else { return }
                self.observeSession()
                let key = SessionKey(current: library.session.current, queue: library.session.queue)
                guard key != self.sessionKey else { return }
                self.sessionKey = key
                self.libraryDirty = true
                self.schedule()
            }
        }
    }

    /// Coalesced: starting an episode changes the player and the library a moment apart.
    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled else { return }
            self?.commit()
        }
    }

    // MARK: Snapshot

    private func commit() {
        trackLocalActivity()
        let next = compose()
        guard next != written, WidgetSnapshotStore.write(next) else { return }
        let nowPlayingChanged = next.nowPlaying != written.nowPlaying
        let onWatchChanged = next.onWatch != written.onWatch
        written = next
        if nowPlayingChanged { WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.nowPlaying) }
        if onWatchChanged { WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.onWatch) }
    }

    private func compose() -> WidgetSnapshot {
        var snapshot = written
        let candidate = nowPlaying()
        snapshot.nowPlaying = Self.equivalent(written.nowPlaying, candidate) ? written.nowPlaying : candidate
        guard let library, libraryDirty else { return snapshot }
        libraryDirty = false
        let queue = library.session.queue
        let episodes = queue.compactMap { library.episode(id: $0) }
        snapshot.upNext = episodes.prefix(WidgetSnapshot.upNextLimit).map { widgetEpisode($0, library: library) }
        snapshot.upNextCount = queue.count
        snapshot.upNextRemaining = episodes.reduce(0) { $0 + Self.left($1) }
        snapshot.onWatch = onWatch(library: library, queue: queue)
        return snapshot
    }

    /// A change in what the Watch plays, after the first look, is its use: it dates the paused session against
    /// the iPhone's push.
    private func trackLocalActivity() {
        guard let player else { return }
        let key = player.isPlaying ? player.episodeID : nil
        if hasObservedPlayer, key != activityKey { lastLocalActivity = Date() }
        activityKey = key
        hasObservedPlayer = true
    }

    /// The playing Watch, else the newest of the iPhone's push and the Watch's paused session.
    private func nowPlaying() -> WidgetSnapshot.NowPlaying? {
        let local = localNowPlaying()
        if local?.isPlaying == true { return local }
        return [phone, local].compactMap { $0 }.max { $0.updatedAt < $1.updatedAt }
    }

    private func localNowPlaying() -> WidgetSnapshot.NowPlaying? {
        guard let library, let player,
              let id = player.episodeID ?? library.session.current,
              let episode = library.episode(id: id) else { return nil }
        let playing = player.isPlaying
        let position = player.episodeID == nil ? library.session.position : player.livePosition
        return WidgetSnapshot.NowPlaying(
            episode: widgetEpisode(episode, library: library), position: position, isPlaying: playing,
            rate: player.episodeID == nil ? library.session.rate : player.rate,
            updatedAt: playing ? Date() : lastLocalActivity ?? library.session.pausedAt ?? .distantPast,
            device: .watch
        )
    }

    /// Same episode, state and rate, and a position that is where the earlier one would have got to.
    private static func equivalent(_ old: WidgetSnapshot.NowPlaying?, _ new: WidgetSnapshot.NowPlaying?) -> Bool {
        guard let old, let new else { return old == nil && new == nil }
        guard old.episode == new.episode, old.isPlaying == new.isPlaying, old.rate == new.rate,
              old.device == new.device else { return false }
        guard new.isPlaying else { return abs(old.position - new.position) < 1 }
        let expected = old.position + max(0, new.updatedAt.timeIntervalSince(old.updatedAt)) * old.rate
        return abs(expected - new.position) < positionTolerance
    }

    // MARK: Episodes

    /// Downloaded and unplayed. Reads the download slice and looks each episode up by key; the episode table is
    /// never scanned. The next one is the earliest in Up Next, else the newest.
    private func onWatch(library: LibraryStore, queue: [EpisodeID]) -> WidgetSnapshot.OnWatch? {
        var rank: [EpisodeID: Int] = [:]
        for (index, id) in queue.enumerated() where rank[id] == nil { rank[id] = index }
        var count = 0
        var remaining: TimeInterval = 0
        var next: StoredEpisode?
        for id in library.downloads.keys {
            guard let episode = library.episode(id: id), !episode.isPlayed else { continue }
            count += 1
            remaining += Self.left(episode)
            guard let best = next else {
                next = episode
                continue
            }
            let (mine, theirs) = (rank[episode.id] ?? .max, rank[best.id] ?? .max)
            if mine != theirs ? mine < theirs : (episode.publicationDate ?? .distantPast) > (best.publicationDate ?? .distantPast) {
                next = episode
            }
        }
        guard count > 0 else { return nil }
        return WidgetSnapshot.OnWatch(
            count: count, remaining: remaining, next: next.map { widgetEpisode($0, library: library) }
        )
    }

    private static func left(_ episode: StoredEpisode) -> TimeInterval {
        max(0, (episode.duration ?? 0) - episode.progress)
    }

    private func widgetEpisode(_ episode: StoredEpisode, library: LibraryStore) -> WidgetSnapshot.Episode {
        WidgetSnapshot.Episode(
            id: "\(episode.id.feedID.rawValue.count):\(episode.id.feedID.rawValue)\(episode.id.guid)",
            title: episode.title,
            podcastTitle: library.podcast(feedID: episode.id.feedID)?.title ?? "Podcast",
            groupName: nil, duration: episode.duration, artworkFile: nil
        )
    }
}
