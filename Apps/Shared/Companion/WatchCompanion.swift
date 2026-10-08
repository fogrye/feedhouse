#if os(watchOS)
import Foundation
import Observation
import FeedHouseCore

@MainActor
final class WatchCompanion {
    let session: CompanionSession
    private let library: LibraryStore
    private let player: WatchPlayer
    private let inbox: CompanionListeningInbox
    /// When the iPhone last sent its catalog. The watch's own feed refresh waits while it is recent.
    static let lastCatalogKey = "FeedHouse.watch.companion.lastCatalogAt"
    #if DEBUG
    private let isUITesting: Bool
    #endif

    init(library: LibraryStore, player: WatchPlayer) {
        self.library = library
        self.player = player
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
                library: library, defaultsKey: pendingKey, restoring: false, keepsMissingEpisodes: false,
                activeEpisode: activeEpisode
            )
            return
        }
        #endif
        session = CompanionSession()
        inbox = CompanionListeningInbox(
            library: library, defaultsKey: pendingKey, restoring: true, keepsMissingEpisodes: false,
            activeEpisode: activeEpisode
        )
    }

    static var catalogIsRecent: Bool {
        let last = UserDefaults.standard.double(forKey: lastCatalogKey)
        return Date().timeIntervalSince1970 - last < 6 * 3600
    }

    func start() {
        session.onListening = { [weak self] updates in self?.enqueue(updates) }
        session.onCatalog = { [weak self] catalog in
            Task { await self?.importCatalog(catalog) }
        }
        session.onActivated = { [weak self] _ in
            guard let self else { return }
            self.inbox.export(to: self.session)
            // An app update never reports a new install to the iPhone, so a reset library asks for its catalog.
            if UserDefaults.standard.double(forKey: Self.lastCatalogKey) == 0 && self.session.isReachable {
                Task { await self.session.requestCatalog() }
            }
        }
        library.onCompanionListeningChanged = { [weak self] change in
            guard change.origin != .companion else { return }
            self?.session.transferListening([.init(episodeID: change.episodeID, state: change.newState)])
        }
        session.start()
        observePlayer()
        observeLibrary()
        Task { await applyPending() }
    }

    func activate() {
        session.activate()
        Task { await applyPending() }
    }

    /// Older episodes of one podcast from the iPhone, after the oldest the watch has.
    func loadMore(_ feedID: FeedID) async {
        let oldest = library.snapshot.episodes.lazy.filter { $0.id.feedID == feedID }
            .compactMap(\.publicationDate).min() ?? .distantFuture
        guard let page = await session.page(of: feedID, before: oldest) else { return }
        await importCatalog(page)
    }

    private func importCatalog(_ catalog: CompanionCatalog) async {
        do {
            try await library.importCompanionCatalog(catalog, activeEpisodeID: player.activeEpisodeID)
            if catalog.complete {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCatalogKey)
            }
        } catch {
            session.reportImportFailure(error)
        }
        await applyPending()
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
}
#endif
