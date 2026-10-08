#if os(watchOS)
import Foundation
import Observation
import FeedHouseCore

@MainActor
final class WatchCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: WatchPlayer
    private let rss: RSSClient
    private let inbox: CompanionListeningInbox
    private var pendingFeeds: Set<URL>
    private var importing = Set<URL>()
    private let pendingFeedsKey = "FeedHouse.watch.companion.pendingFeeds"
    #if DEBUG
    private let isUITesting: Bool
    #endif

    init(library: LibraryStore, player: WatchPlayer, rss: RSSClient = RSSClient()) {
        self.library = library
        self.player = player
        self.rss = rss
        let pendingKey = "FeedHouse.watch.companion.pendingListening"
        let activeEpisode: @MainActor () -> EpisodeID? = { [weak player] in player?.activeEpisodeID }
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
            inbox = CompanionListeningInbox(
                library: library, defaultsKey: pendingKey, restoring: false, activeEpisode: activeEpisode
            )
            pendingFeeds = []
            return
        }
        #endif
        session = CompanionSession()
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: pendingKey, restoring: true, activeEpisode: activeEpisode
        )
        pendingFeeds = Set(
            (UserDefaults.standard.data(forKey: pendingFeedsKey))
                .flatMap { try? JSONDecoder().decode([URL].self, from: $0) } ?? []
        )
    }

    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onFeeds = { [weak self] feeds in self?.enqueueFeeds(feeds) }
        session.onActivated = { [weak self] in
            guard let self else { return }
            self.inbox.export(to: self.session)
        }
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

    private func enqueue(_ changes: [CompanionListeningUpdate]) {
        inbox.enqueue(changes)
        Task { await applyPending() }
    }

    private func applyPending() async {
        #if DEBUG
        if isUITesting { return }
        #endif
        await inbox.apply()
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
