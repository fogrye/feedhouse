#if os(watchOS)
import Foundation
import Observation
import PodKnotCore

@MainActor
final class WatchCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: WatchPlayer
    private let rss: RSSClient
    private var pending: [CompanionListeningUpdate]
    private var pendingFeeds: Set<URL>
    private var isApplying = false
    private var importing = Set<URL>()
    private let pendingKey = "PodKnot.watch.companion.pendingListening"
    private let pendingFeedsKey = "PodKnot.watch.companion.pendingFeeds"
    #if DEBUG
    private let isUITesting: Bool
    #endif

    init(library: LibraryStore, player: WatchPlayer, rss: RSSClient = RSSClient()) {
        self.library = library
        self.player = player
        self.rss = rss
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        isUITesting = arguments.contains("--watch-ui-testing")
        if isUITesting {
            let fixture: CompanionRemoteSnapshot?
            if arguments.contains("--watch-companion-fixture"),
               let episode = library.snapshot.episodes.first {
                let podcast = library.podcast(feedID: episode.id.feedID)
                fixture = CompanionRemoteSnapshot(
                    episodeID: episode.id, title: episode.title, podcastTitle: podcast?.title,
                    artworkURL: episode.artworkURL ?? podcast?.artworkURL,
                    position: 0, duration: episode.duration, isPlaying: false,
                    queue: library.snapshot.episodes.prefix(8).map {
                        CompanionQueueItem(
                            episodeID: $0.id, title: $0.title,
                            podcastTitle: library.podcast(feedID: $0.id.feedID)?.title ?? "Podcast"
                        )
                    },
                    rate: 1
                )
            } else { fixture = nil }
            session = CompanionSession(testFixture: fixture)
            pending = []
            pendingFeeds = []
            return
        }
        #endif
        session = CompanionSession()
        pending = (UserDefaults.standard.data(forKey: pendingKey))
            .flatMap { try? JSONDecoder().decode([CompanionListeningUpdate].self, from: $0) } ?? []
        pendingFeeds = Set(
            (UserDefaults.standard.data(forKey: pendingFeedsKey))
                .flatMap { try? JSONDecoder().decode([URL].self, from: $0) } ?? []
        )
    }

    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onFeeds = { [weak self] feeds in self?.enqueueFeeds(feeds) }
        session.onActivated = { [weak self] in self?.exportListening() }
        library.onCompanionListeningChanged = { [weak self] change in
            guard change.origin != .companion else { return }
            self?.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
        }
        session.start()
        observePlayer()
        observeLibrary()
        Task {
            await applyPending()
            await importFeeds()
        }
    }

    func activate() {
        session.activate()
        Task {
            await applyPending()
            await importFeeds()
        }
    }

    private func observePlayer() {
        withObservationTracking {
            _ = player.activeEpisodeID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observePlayer()
                await self.applyPending()
            }
        }
    }

    private func observeLibrary() {
        withObservationTracking {
            _ = library.snapshot.episodes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeLibrary()
                await self.applyPending()
            }
        }
    }

    private func exportListening() {
        let states = library.snapshot.episodes.compactMap { episode -> CompanionListeningUpdate? in
            guard episode.listening.updatedAt != nil else { return nil }
            return .init(episodeID: episode.id, state: episode.listening)
        }
        for start in stride(from: 0, to: states.count, by: 30) {
            session.transferListening(Array(states[start..<min(start + 30, states.count)]))
        }
    }

    private func enqueue(_ changes: [CompanionListeningUpdate]) {
        for change in changes {
            // Keep both pass boundaries and later seeks in their delivery order.
            guard !pending.contains(change) else { continue }
            pending.append(change)
        }
        persistPending()
        Task { await applyPending() }
    }

    private func persistPending() {
        if pending.isEmpty { UserDefaults.standard.removeObject(forKey: pendingKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: pendingKey) }
    }

    private func applyPending() async {
        #if DEBUG
        if isUITesting { return }
        #endif
        guard !isApplying, !pending.isEmpty else { return }
        isApplying = true
        defer { isApplying = false }
        let count = pending.count
        var retained: [CompanionListeningUpdate] = []
        for update in pending.prefix(count) {
            do {
                let applied = try await library.applyCompanionListening(update) { [weak player] in
                    player?.activeEpisodeID
                }
                if !applied { retained.append(update) }
            } catch { retained.append(update) }
        }
        pending = retained + Array(pending.dropFirst(count))
        persistPending()
    }

    private func enqueueFeeds(_ feeds: [URL]) {
        pendingFeeds.formUnion(feeds)
        persistPendingFeeds()
        Task { await importFeeds() }
    }

    private func persistPendingFeeds() {
        if pendingFeeds.isEmpty { UserDefaults.standard.removeObject(forKey: pendingFeedsKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(Array(pendingFeeds)), forKey: pendingFeedsKey) }
    }

    private func importFeeds() async {
        #if DEBUG
        if isUITesting { return }
        #endif
        for url in pendingFeeds {
            if library.podcast(url: url) != nil {
                pendingFeeds.remove(url)
                persistPendingFeeds()
                continue
            }
            guard importing.insert(url).inserted else { continue }
            defer { importing.remove(url) }
            // The watch fetches the public feed itself; enclosure downloads always stay local.
            if case .modified(let podcast, _) = try? await rss.fetch(url: url),
               (try? await library.follow(podcast)) != nil {
                pendingFeeds.remove(url)
                persistPendingFeeds()
                await applyPending()
            }
        }
    }
}
#endif
