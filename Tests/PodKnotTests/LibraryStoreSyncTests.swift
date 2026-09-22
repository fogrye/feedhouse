import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
final class LibraryStoreSyncTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    @MainActor
    func testLocalSyncMutationsFollowSuccessfulSavesAndIgnoreNonSyncState() throws {
        try assertFailedFollowDoesNotEmitSyncMutation(in: directory, podcast: podcast)

        let store = try LibraryStore(storeURL: storeURL)
        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")

        try store.setQueue([second])
        try store.setPlayback(current: first, position: 12.8)
        try store.setPlaybackState(
            current: first,
            position: 12.8,
            queue: [second],
            rate: 1.5,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )

        XCTAssertEqual(mutations.count, 2)
        guard let firstMutation = mutations.first,
              case let .subscription(url: url, isSubscribed: isSubscribed) = firstMutation
        else {
            return XCTFail("Expected a follow mutation")
        }
        XCTAssertEqual(url, podcast.requestedURL)
        XCTAssertTrue(isSubscribed)
        assertPlaybackMutation(mutations[1], podcast: podcast)

        try store.setPlayed(first, isPlayed: true)
        try store.setPlayed(first, isPlayed: false)
        try store.unfollow(feedID: feedID)

        XCTAssertEqual(mutations.count, 5)
        assertPlayedAndUnfollowMutations(mutations, requestedURL: podcast.requestedURL)
    }

    @MainActor
    func testLocalEpisodeActionsFollowStateTransitions() throws {
        let store = try LibraryStore(storeURL: storeURL)
        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        mutations.removeAll()

        try store.setPlayed(episodeID, isPlayed: true)
        try store.setPlayed(episodeID, isPlayed: true)
        try store.setPlayed(episodeID, isPlayed: false)
        try store.setPlayed(episodeID, isPlayed: false)
        XCTAssertThrowsError(try store.setPlayed(EpisodeID(feedID: feedID, guid: "unknown"), isPlayed: true)) {
            XCTAssertEqual($0 as? LibraryStoreError, .durationUnavailable)
        }
        XCTAssertNoThrow(try store.setPlayed(EpisodeID(feedID: feedID, guid: "unknown"), isPlayed: false))
        try store.recordDownload(episodeID: episodeID, relativePath: "downloads/one.mp3", byteCount: 1)
        try store.recordDownload(episodeID: episodeID, relativePath: "downloads/replacement.mp3", byteCount: 2)
        try store.removeDownload(episodeID: episodeID)
        try store.removeDownload(episodeID: episodeID)

        let actions = mutations.compactMap { mutation -> GPodderEpisodeAction? in
            guard case let .episode(action) = mutation else { return nil }
            return action
        }
        XCTAssertEqual(actions.map(\.action), ["play", "new", "download", "delete"])
        XCTAssertEqual(actions[0].position, 60)
        XCTAssertEqual(actions[1].position, 0)
    }

    @MainActor
    func testUnknownDurationProgressActionOmitsStartedAndTotal() throws {
        let store = try LibraryStore(storeURL: storeURL)
        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "unknown")
        mutations.removeAll()

        try store.setPlayback(current: episodeID, position: 15)

        guard mutations.count == 1, case let .episode(action) = mutations[0] else {
            return XCTFail("Expected a playback mutation")
        }
        XCTAssertEqual(action.position, 15)
        XCTAssertNil(action.started)
        XCTAssertNil(action.total)
    }

    @MainActor
    func testFailedDownloadDoesNotEmitActionOrChangeSnapshot() throws {
        var saves = 0
        let store = try LibraryStore(storeURL: storeURL, saveHook: {
            saves += 1
            if saves == 2 {
                throw NSError(domain: "LibraryStoreSyncTests", code: 1)
            }
        })
        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        mutations.removeAll()

        XCTAssertThrowsError(
            try store.recordDownload(episodeID: episodeID, relativePath: "downloads/one.mp3", byteCount: 1)
        )
        XCTAssertNil(store.episode(id: episodeID)?.download)
        XCTAssertTrue(mutations.isEmpty)
    }

    @MainActor
    func testDownloadSyncCallbackFailureRollsBackPersistedMetadata() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let metadata = DownloadMetadata(relativePath: "downloads/one.mp3", byteCount: 1)
        try store.recordDownload(
            episodeID: episodeID,
            relativePath: metadata.relativePath,
            byteCount: metadata.byteCount
        )
        store.onSyncMutation = { _ in
            throw NSError(domain: "LibraryStoreSyncTests", code: 1)
        }

        XCTAssertThrowsError(try store.removeDownload(episodeID: episodeID)) { error in
            let error = error as NSError
            XCTAssertEqual(error.domain, "LibraryStoreSyncTests")
            XCTAssertEqual(error.code, 1)
        }
        XCTAssertEqual(store.episode(id: episodeID)?.download, metadata)
        XCTAssertEqual(try LibraryStore(storeURL: storeURL).episode(id: episodeID)?.download, metadata)
    }

    @MainActor
    func testFollowSyncCallbackFailureRollsBackNewRecords() throws {
        let store = try LibraryStore(storeURL: storeURL)
        let previousSnapshot = store.snapshot
        store.onSyncMutation = { _ in
            throw NSError(domain: "LibraryStoreSyncTests", code: 1)
        }

        XCTAssertThrowsError(try store.follow(podcast))
        XCTAssertEqual(store.snapshot, previousSnapshot)
        XCTAssertEqual(try LibraryStore(storeURL: storeURL).snapshot, previousSnapshot)
    }

    @MainActor
    func testRefollowSyncCallbackFailureRestoresExistingSubscription() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected a remote follow")
        }
        try store.applyRemoteUnfollow(podcastURL: podcast.requestedURL)
        let previousSnapshot = store.snapshot
        store.onSyncMutation = { _ in
            throw NSError(domain: "LibraryStoreSyncTests", code: 1)
        }

        XCTAssertThrowsError(try store.follow(podcast))
        XCTAssertEqual(store.snapshot, previousSnapshot)
        XCTAssertEqual(try LibraryStore(storeURL: storeURL).snapshot, previousSnapshot)
        XCTAssertNil(store.podcast(feedID: feedID))
    }

    @MainActor
    func testUnfollowSyncCallbackFailureRestoresSubscription() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a follow")
        }
        let previousSnapshot = store.snapshot
        store.onSyncMutation = { _ in
            throw NSError(domain: "LibraryStoreSyncTests", code: 1)
        }

        XCTAssertThrowsError(try store.unfollow(feedID: feedID))
        XCTAssertEqual(store.snapshot, previousSnapshot)
        XCTAssertEqual(try LibraryStore(storeURL: storeURL).snapshot, previousSnapshot)
    }

    @MainActor
    func testPlaybackStateSyncCallbackFailureRollsBackPersistedStateAndRetries() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        try store.setPlaybackState(
            current: first,
            position: 12,
            queue: [second],
            rate: 1.5,
            sleepDeadline: Date(timeIntervalSince1970: 42),
            sleepEndEpisode: second
        )
        let previousSnapshot = store.snapshot
        store.onSyncMutation = { _ in
            throw NSError(domain: "LibraryStoreSyncTests", code: 1)
        }

        XCTAssertThrowsError(try store.setPlaybackState(
            current: first,
            position: 34,
            queue: [],
            rate: 2,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        ))
        XCTAssertEqual(store.snapshot, previousSnapshot)
        XCTAssertEqual(try LibraryStore(storeURL: storeURL).snapshot, previousSnapshot)

        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        try store.setPlaybackState(
            current: first,
            position: 34,
            queue: [],
            rate: 2,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        guard mutations.count == 1, case let .episode(action) = mutations[0] else {
            return XCTFail("Expected a retried playback mutation")
        }
        XCTAssertEqual(action.position, 34)
    }

    @MainActor
    func testSyncLookupMapsNormalizedAliasesGUIDAndEnclosure() throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let requestedAlias = URL(string: "https://EXAMPLE.com/feed.xml#ignored")!
        let effectiveAlias = URL(string: "https://EXAMPLE.com/redirect.xml#ignored")!

        XCTAssertEqual(store.podcast(url: requestedAlias)?.feedID, feedID)
        XCTAssertEqual(store.podcast(url: effectiveAlias)?.feedID, feedID)
        XCTAssertEqual(
            store.episode(
                podcastURL: requestedAlias,
                guid: "one",
                enclosureURL: URL(string: "https://example.com/not-one.mp3")!
            )?.id,
            first
        )
        XCTAssertEqual(
            store.episode(
                podcastURL: effectiveAlias,
                guid: "missing",
                enclosureURL: URL(string: "https://example.com/one.mp3")!
            )?.id,
            first
        )
    }

    @MainActor
    // swiftlint:disable:next function_body_length
    func testRemoteSyncPersistsProgressTransitionsWithoutEchoingMutations() throws {
        var saveCount = 0
        let store = try LibraryStore(storeURL: storeURL, saveHook: { saveCount += 1 })
        var mutations: [LibrarySyncMutation] = []
        var remotePlaybackPositions: [(EpisodeID, TimeInterval)] = []
        store.onSyncMutation = { mutations.append($0) }
        store.onRemotePlaybackPosition = { episodeID, position in
            XCTAssertEqual(store.snapshot.position, position)
            remotePlaybackPositions.append((episodeID, position))
        }
        guard case let .followed(feedID) = try store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected a remote follow")
        }
        XCTAssertTrue(mutations.isEmpty)
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        try store.setPlayback(current: first, position: 0)
        mutations.removeAll()
        saveCount = 0

        try assertRemoteProgressBatch(
            in: store,
            episodes: (first, second),
            podcast: podcast,
            observations: ({ saveCount }, { mutations }),
            storeURL: storeURL
        )
        XCTAssertEqual(remotePlaybackPositions.count, 1)
        XCTAssertEqual(remotePlaybackPositions.first?.0, first)
        XCTAssertEqual(remotePlaybackPositions.first?.1, 23)

        try assertRemoteReset(in: store, first: first, podcast: podcast)
        XCTAssertEqual(remotePlaybackPositions.last?.0, first)
        XCTAssertEqual(remotePlaybackPositions.last?.1, 0)
        let savesBeforeEqualPosition = saveCount
        let positionCountBeforeEqualPosition = remotePlaybackPositions.count
        try store.applyRemoteEpisodeActions([
            GPodderEpisodeAction(
                podcast: podcast.requestedURL.absoluteString,
                episode: "https://example.com/one.mp3",
                guid: "one",
                action: "new",
                timestamp: 4,
                position: 0
            )
        ])
        XCTAssertEqual(saveCount, savesBeforeEqualPosition)
        XCTAssertEqual(remotePlaybackPositions.count, positionCountBeforeEqualPosition + 1)
        XCTAssertEqual(remotePlaybackPositions.last?.0, first)
        XCTAssertEqual(remotePlaybackPositions.last?.1, 0)
        try store.applyRemoteUnfollow(
            podcastURL: URL(string: "https://EXAMPLE.com/redirect.xml#ignored")!
        )
        XCTAssertTrue(mutations.isEmpty)
        let reloaded = try LibraryStore(storeURL: storeURL)
        XCTAssertTrue(reloaded.snapshot.podcasts.isEmpty)
        XCTAssertEqual(reloaded.episode(id: first)?.progress, 0)
        XCTAssertEqual(reloaded.snapshot.position, 0)
    }

    @MainActor
    func testRefreshDoesNotRefollowPodcastUnfollowedDuringFetch() async throws {
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.follow(podcast) else {
            return XCTFail("Expected a follow")
        }
        var mutations: [LibrarySyncMutation] = []
        store.onSyncMutation = { mutations.append($0) }
        let fetch = HeldPodcastFetch(podcast)

        let refresh = Task {
            await store.refreshFollowedPodcasts { _ in await fetch.fetch() }
        }
        await fetch.waitForFetch()
        try store.unfollow(feedID: feedID)
        fetch.release()
        await refresh.value

        XCTAssertNil(store.podcast(feedID: feedID))
        XCTAssertEqual(mutations, [.subscription(url: podcast.requestedURL, isSubscribed: false)])
    }

    @MainActor
    func testRemoteCompletePlayKeepsRemoteTotalForUnknownRSSDuration() async throws {
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/unknown-duration.xml")!,
            effectiveURL: URL(string: "https://example.com/unknown-duration.xml")!,
            title: "Unknown duration",
            episodes: [
                Episode(
                    guid: "unknown-duration",
                    title: "Unknown duration",
                    enclosureURL: URL(string: "https://example.com/unknown-duration.mp3")!,
                    duration: nil
                )
            ]
        )
        let store = try LibraryStore(storeURL: storeURL)
        guard case let .followed(feedID) = try store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected a remote follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "unknown-duration")

        try store.applyRemoteEpisodeActions([
            GPodderEpisodeAction(
                podcast: podcast.requestedURL.absoluteString,
                episode: "https://example.com/unknown-duration.mp3",
                guid: "unknown-duration",
                action: "play",
                timestamp: 1,
                position: 90,
                total: 90
            )
        ])
        XCTAssertEqual(store.episode(id: episodeID)?.duration, 90)
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 90)

        await store.refreshFollowedPodcasts { _ in podcast }

        XCTAssertEqual(store.episode(id: episodeID)?.duration, 90)
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 90)
    }

    @MainActor
    func testRemoteEpisodeActionsUseNewestResolvedEpisodeRegardlessOfOrder() throws {
        let newerNew = GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/one.mp3",
            guid: "missing",
            action: "new",
            timestamp: 2,
            position: 0
        )
        let olderPlay = GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/not-one.mp3",
            guid: "one",
            action: "play",
            timestamp: 1,
            position: 23
        )

        for (index, actions) in [[newerNew, olderPlay], [olderPlay, newerNew]].enumerated() {
            let store = try LibraryStore(
                storeURL: directory.appendingPathComponent("remote-order-\(index).store")
            )
            guard case let .followed(feedID) = try store.applyRemoteFollow(podcast) else {
                return XCTFail("Expected a remote follow")
            }
            let episodeID = EpisodeID(feedID: feedID, guid: "one")

            try store.applyRemoteEpisodeActions(actions)

            XCTAssertEqual(store.episode(id: episodeID)?.progress, 0)
        }
    }

    private var storeURL: URL {
        directory.appendingPathComponent("library.store")
    }

    private var podcast: Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/redirect.xml")!,
            title: "Example",
            episodes: [
                Episode(
                    guid: "one",
                    title: "One",
                    enclosureURL: URL(string: "https://example.com/one.mp3")!,
                    duration: 60
                ),
                Episode(
                    guid: "two",
                    title: "Two",
                    enclosureURL: URL(string: "https://example.com/two.mp3")!,
                    duration: 120
                ),
                Episode(
                    guid: "unknown",
                    title: "Unknown",
                    enclosureURL: URL(string: "https://example.com/unknown.mp3")!
                )
            ]
        )
    }
}

@MainActor
private final class HeldPodcastFetch {
    private let podcast: Podcast
    private var didFetch = false
    private var didRelease = false
    private var fetchStarted: CheckedContinuation<Void, Never>?
    private var fetchRelease: CheckedContinuation<Void, Never>?

    init(_ podcast: Podcast) {
        self.podcast = podcast
    }

    func fetch() async -> Podcast {
        didFetch = true
        fetchStarted?.resume()
        fetchStarted = nil
        if !didRelease {
            await withCheckedContinuation { fetchRelease = $0 }
        }
        return podcast
    }

    func waitForFetch() async {
        guard !didFetch else { return }
        await withCheckedContinuation { fetchStarted = $0 }
    }

    func release() {
        didRelease = true
        fetchRelease?.resume()
        fetchRelease = nil
    }
}

@MainActor
private func assertFailedFollowDoesNotEmitSyncMutation(
    in directory: URL,
    podcast: Podcast
) throws {
    let failingStore = try LibraryStore(
        storeURL: directory.appendingPathComponent("failing.store"),
        saveHook: { throw NSError(domain: "LibraryStoreIntegrationTests", code: 1) }
    )
    var failedMutations: [LibrarySyncMutation] = []
    failingStore.onSyncMutation = { failedMutations.append($0) }

    XCTAssertThrowsError(try failingStore.follow(podcast))
    XCTAssertTrue(failedMutations.isEmpty)
}

@MainActor
private func assertPlaybackMutation(_ mutation: LibrarySyncMutation, podcast: Podcast) {
    guard case let .episode(playbackAction) = mutation else {
        return XCTFail("Expected a playback mutation")
    }
    XCTAssertEqual(playbackAction.podcast, podcast.requestedURL.absoluteString)
    XCTAssertEqual(playbackAction.episode, "https://example.com/one.mp3")
    XCTAssertEqual(playbackAction.guid, "one")
    XCTAssertEqual(playbackAction.action, "play")
    XCTAssertEqual(playbackAction.position, 12)
    XCTAssertEqual(playbackAction.started, 0)
    XCTAssertEqual(playbackAction.total, 60)
}

private func assertPlayedAndUnfollowMutations(
    _ mutations: [LibrarySyncMutation],
    requestedURL: URL
) {
    guard case let .episode(completedAction) = mutations[2],
          case let .episode(newAction) = mutations[3],
          case let .subscription(url: unfollowURL, isSubscribed: isSubscribed) = mutations[4]
    else {
        return XCTFail("Expected played, new, and unfollow mutations")
    }
    XCTAssertEqual(completedAction.action, "play")
    XCTAssertEqual(completedAction.position, 60)
    XCTAssertEqual(newAction.action, "new")
    XCTAssertEqual(newAction.position, 0)
    XCTAssertEqual(unfollowURL, requestedURL)
    XCTAssertFalse(isSubscribed)
}

@MainActor
private func assertRemoteProgressBatch(
    in store: LibraryStore,
    episodes: (first: EpisodeID, second: EpisodeID),
    podcast: Podcast,
    observations: (saveCount: () -> Int, mutations: () -> [LibrarySyncMutation]),
    storeURL: URL
) throws {
    try store.applyRemoteEpisodeActions([
        GPodderEpisodeAction(
            podcast: "https://EXAMPLE.com/redirect.xml#ignored",
            episode: "https://example.com/one.mp3",
            guid: "missing",
            action: "play",
            timestamp: 1,
            position: 23
        ),
        GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/not-two.mp3",
            guid: "two",
            action: "play",
            timestamp: 2,
            position: 95,
            total: 100
        )
    ])
    XCTAssertEqual(observations.saveCount(), 1)
    XCTAssertTrue(observations.mutations().isEmpty)
    XCTAssertEqual(store.episode(id: episodes.first)?.progress, 23)
    XCTAssertEqual(store.episode(id: episodes.second)?.progress, 120)
    XCTAssertEqual(store.snapshot.position, 23)
    let reloaded = try LibraryStore(storeURL: storeURL)
    XCTAssertEqual(reloaded.episode(id: episodes.first)?.progress, 23)
    XCTAssertEqual(reloaded.episode(id: episodes.second)?.progress, 120)
    XCTAssertEqual(reloaded.snapshot.position, 23)
}

@MainActor
private func assertRemoteReset(
    in store: LibraryStore,
    first: EpisodeID,
    podcast: Podcast
) throws {
    try store.applyRemoteEpisodeActions([
        GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/one.mp3",
            guid: "one",
            action: "new",
            timestamp: 3,
            position: 40
        )
    ])
    XCTAssertEqual(store.episode(id: first)?.progress, 0)
    XCTAssertEqual(store.snapshot.position, 0)
}

// swiftlint:enable file_length
