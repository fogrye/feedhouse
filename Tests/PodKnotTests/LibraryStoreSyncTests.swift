import Foundation
import Observation
import Synchronization
import XCTest
@testable import PodKnot
import PodKnotCore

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
    func testCanonicalMutationsCreateExactDomainsAndUrgencies() async throws {
        let store = try await makeStore()
        var requests: [(GPodderSyncDomain, GPodderSyncUrgency)] = []
        store.onSyncNeeded = { requests.append(($0, $1)) }
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")

        try await store.setPlayback(current: episodeID, position: 12)
        try await store.setPlayed(episodeID, isPlayed: false)

        XCTAssertEqual(requests.map(\.0), [.subscriptions, .playback, .playback])
        XCTAssertEqual(requests.map(\.1), [.immediate, .deferred, .immediate])
        let markers = try await store.syncMarkers()
        XCTAssertEqual(Set(markers.map(\.domain)), [.subscriptions, .playback])
        guard case let .playback(action) = try XCTUnwrap(
            markers.first { $0.domain == .playback }
        ).payload else {
            return XCTFail("Expected playback payload")
        }
        XCTAssertEqual(action.action, "play")
        XCTAssertEqual(action.position, 0)
        XCTAssertEqual(Set(markers.map(\.domain.rawValue)), ["subscription", "playback"])
    }

    @MainActor
    func testMarkersUseUUIDGenerationAndSurviveRelaunch() async throws {
        let generation = UUID()
        let store = try await LibraryStore.open(storeURL: storeURL)
        _ = try await store.configureSyncAccount(
            serverURL: syncURL,
            username: "user",
            deviceID: "phone",
            generation: generation
        )
        _ = try await store.follow(podcast)

        let account = try await store.syncAccount()
        let markers = try await store.syncMarkers()
        XCTAssertEqual(account?.generation, generation)
        XCTAssertEqual(markers.first?.generation, generation)
        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        let reloadedAccount = try await reloaded.syncAccount()
        let reloadedMarkers = try await reloaded.syncMarkers()
        XCTAssertEqual(reloadedAccount?.generation, generation)
        XCTAssertEqual(reloadedMarkers.first?.generation, generation)
    }

    @MainActor
    func testRemotePlaybackSkipsActiveEpisodeThenRemoteWinsAndClearsDirtyMarker() async throws {
        let store = try await makeStore()
        guard case let .followed(feedID) = try await store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try await store.setPlayback(current: episodeID, position: 12)
        let action = playAction(position: 30)

        try await commitRemoteEpisodeActions(
            store,
            [action],
            cursor: 20,
            pulledAt: Date(timeIntervalSince1970: 20),
            isFullPull: false,
            activeEpisodeID: episodeID
        )
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 12)
        let markersAfterActiveCommit = try await store.syncMarkers()
        XCTAssertEqual(markersAfterActiveCommit.map(\.domain), [.playback])

        try await commitRemoteEpisodeActions(
            store,
            [action],
            cursor: 20,
            pulledAt: Date(timeIntervalSince1970: 20),
            isFullPull: false,
            activeEpisodeID: nil
        )
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 30)
        let markersAfterRemoteWins = try await store.syncMarkers()
        let account = try await store.syncAccount()
        XCTAssertTrue(markersAfterRemoteWins.isEmpty)
        XCTAssertEqual(account?.actionCursor, 20)
    }

    @MainActor
    func testRemoteSubscriptionChangesOverrideLocalIntentAndClearMarker() async throws {
        let store = try await makeStore()
        let url = podcast.requestedURL
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected local follow")
        }

        _ = try await commitRemoteSubscriptions(
            store,
            additions: [],
            removals: [url],
            cursor: 1,
            pulledAt: Date(timeIntervalSince1970: 1)
        )
        let afterRemovalCandidates = try await store.hydrationCandidates(now: .now)
        let afterRemovalMarkers = try await store.syncMarkers()
        XCTAssertFalse(afterRemovalCandidates.contains { $0.feedID == feedID })
        XCTAssertFalse(afterRemovalMarkers.contains { $0.domain == .subscriptions })

        guard case .followed = try await store.follow(podcast) else {
            return XCTFail("Expected local follow after remote removal")
        }
        _ = try await commitRemoteSubscriptions(
            store,
            additions: [url],
            removals: [],
            cursor: 2,
            pulledAt: Date(timeIntervalSince1970: 2)
        )
        let afterAddCandidates = try await store.hydrationCandidates(now: .now)
        let afterAddMarkers = try await store.syncMarkers()
        XCTAssertTrue(afterAddCandidates.contains { $0.feedID == feedID })
        XCTAssertFalse(afterAddMarkers.contains { $0.domain == .subscriptions })

        try await store.unfollow(feedID: feedID)
        _ = try await commitRemoteSubscriptions(
            store,
            additions: [],
            removals: [],
            cursor: 3,
            pulledAt: Date(timeIntervalSince1970: 3),
            replaceAll: true
        )
        let afterReplaceCandidates = try await store.hydrationCandidates(now: .now)
        let afterReplaceMarkers = try await store.syncMarkers()
        XCTAssertFalse(afterReplaceCandidates.contains { $0.feedID == feedID })
        XCTAssertFalse(afterReplaceMarkers.contains { $0.domain == .subscriptions })

        guard case .followed = try await store.follow(podcast) else {
            return XCTFail("Expected local follow after current snapshot")
        }
        try await store.unfollow(feedID: feedID)
        let hydration = try await commitRemoteSubscriptions(
            store,
            additions: [url],
            removals: [],
            cursor: 4,
            pulledAt: Date(timeIntervalSince1970: 4),
            replaceAll: true
        )
        XCTAssertTrue(hydration.contains(feedID))
        let finalMarkers = try await store.syncMarkers()
        XCTAssertFalse(finalMarkers.contains { $0.domain == .subscriptions })
    }

    @MainActor
    func testCursorZeroSnapshotPreservesPendingIntentUnlessDeltaConflicts() async throws {
        let store = try await makeStore()
        let url = podcast.requestedURL
        _ = try await store.configureSyncAccount(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "user",
            deviceID: "phone"
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected local follow")
        }
        let existingMarkers = try await store.syncMarkers()
        let marker = try XCTUnwrap(existingMarkers.first { $0.domain == .subscriptions })

        _ = try await commitRemoteSubscriptions(
            store,
            additions: [],
            removals: [],
            cursor: 0,
            pulledAt: Date(timeIntervalSince1970: 1),
            replaceAll: true,
            preservingUnchangedMarkers: true
        )
        let unchangedCandidates = try await store.hydrationCandidates(now: .now)
        let unchangedMarkers = try await store.syncMarkers()
        XCTAssertTrue(unchangedCandidates.contains { $0.feedID == feedID })
        XCTAssertTrue(unchangedMarkers.contains(marker))

        _ = try await commitRemoteSubscriptions(
            store,
            additions: [],
            removals: [url],
            cursor: 1,
            pulledAt: Date(timeIntervalSince1970: 2),
            replaceAll: true,
            preservingUnchangedMarkers: true,
            explicitlyChangedURLs: [url.absoluteString]
        )
        let removedCandidates = try await store.hydrationCandidates(now: .now)
        let removedMarkers = try await store.syncMarkers()
        XCTAssertFalse(removedCandidates.contains { $0.feedID == feedID })
        XCTAssertFalse(removedMarkers.contains { $0.domain == .subscriptions })

        guard case .followed = try await store.follow(podcast) else {
            return XCTFail("Expected local follow before conflicting remote add")
        }
        try await store.unfollow(feedID: feedID)
        _ = try await commitRemoteSubscriptions(
            store,
            additions: [url],
            removals: [],
            cursor: 2,
            pulledAt: Date(timeIntervalSince1970: 3),
            replaceAll: true,
            preservingUnchangedMarkers: true,
            explicitlyChangedURLs: [url.absoluteString]
        )
        let addedCandidates = try await store.hydrationCandidates(now: .now)
        let addedMarkers = try await store.syncMarkers()
        XCTAssertTrue(addedCandidates.contains { $0.feedID == feedID })
        XCTAssertFalse(addedMarkers.contains { $0.domain == .subscriptions })
    }
    @MainActor
    func testRemoteSubscriptionPersistsURLStubBeforeHydration() async throws {
        let store = try await makeStore()
        let remoteURL = URL(string: "https://remote.example/feed.xml")!

        let hydration = try await commitRemoteSubscriptions(
            store,
            additions: [remoteURL],
            removals: [],
            cursor: 8,
            pulledAt: Date(timeIntervalSince1970: 8)
        )

        XCTAssertEqual(hydration.count, 1)
        XCTAssertEqual(store.podcast(url: remoteURL)?.title, "remote.example")
        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.podcast(url: remoteURL)?.requestedURL, remoteURL)
        let account = try await reloaded.syncAccount()
        let cursors = try await reloaded.podcastActionCursors()
        XCTAssertEqual(account?.subscriptionCursor, 8)
        XCTAssertNil(cursors.first?.lastPulledAt)
    }

    @MainActor
    func testUseServerBaselineReplacesSyncRowsButPreservesDeviceState() async throws {
        let store = try await makeStore()
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let queuedEpisodeID = EpisodeID(feedID: feedID, guid: "two")
        let deadline = Date(timeIntervalSince1970: 500)
        let playbackSave = store.enqueuePlaybackState(
            current: episodeID,
            position: 12,
            queue: [queuedEpisodeID],
            rate: 1.5,
            sleepDeadline: deadline,
            sleepEndEpisode: queuedEpisodeID
        )
        try await playbackSave.value
        try await store.recordDownload(episodeID: episodeID, relativePath: "one.mp3", byteCount: 7)
        let oldAccount = try await store.syncAccount()
        let oldGeneration = try XCTUnwrap(oldAccount?.generation)
        let newGeneration = UUID()
        let remoteURL = URL(string: "https://remote.example/feed.xml")!

        _ = try await store.commitSyncBaseline(
            configuration: configuration,
            generation: newGeneration,
            subscriptions: .init(add: [remoteURL.absoluteString], remove: [], timestamp: 9),
            actions: .init(actions: [], serverTimestamp: 11),
            strategy: .useServer,
            activeEpisodeID: nil,
            at: Date(timeIntervalSince1970: 20),
            validating: {}
        )

        XCTAssertNotEqual(oldGeneration, newGeneration)
        let newAccount = try await store.syncAccount()
        XCTAssertEqual(newAccount?.generation, newGeneration)
        XCTAssertEqual(store.snapshot.podcasts.map(\.requestedURL), [remoteURL])
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 0)
        XCTAssertEqual(store.snapshot.current, episodeID)
        XCTAssertEqual(store.snapshot.queue, [queuedEpisodeID])
        XCTAssertEqual(store.snapshot.rate, 1.5)
        XCTAssertEqual(store.snapshot.sleepEndEpisode, queuedEpisodeID)
        XCTAssertEqual(store.snapshot.downloads[episodeID]?.relativePath, "one.mp3")
        let markers = try await store.syncMarkers()
        let cursors = try await store.podcastActionCursors()
        XCTAssertTrue(markers.isEmpty)
        XCTAssertEqual(cursors.map(\.generation), [newGeneration])
        XCTAssertEqual(store.snapshot.position, 0)
        XCTAssertEqual(newAccount?.lastSuccessfulSync, Date(timeIntervalSince1970: 20))
    }

    @MainActor
    func testMergeBaselineKeepsUnionAndMarksLocalOnlyState() async throws {
        let store = try await makeStore()
        guard case let .followed(feedID) = try await store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try await store.setPlayback(current: episodeID, position: 15)
        let remoteURL = URL(string: "https://remote.example/feed.xml")!

        _ = try await store.commitSyncBaseline(
            configuration: configuration,
            generation: UUID(),
            subscriptions: .init(add: [remoteURL.absoluteString], remove: [], timestamp: 4),
            actions: .init(actions: [], serverTimestamp: 5),
            strategy: .merge,
            activeEpisodeID: nil,
            at: Date(timeIntervalSince1970: 20),
            validating: {}
        )

        XCTAssertEqual(Set(store.snapshot.podcasts.map(\.requestedURL)), [podcast.requestedURL, remoteURL])
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 15)
        let markers = try await store.syncMarkers()
        XCTAssertEqual(Set(markers.map(\.domain)), [.subscriptions, .playback])
    }
    @MainActor
    func testBaselineSaveFailureRollsBackAccountAndLibrary() async throws {
        let failSave = Mutex(false)
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            if failSave.withLock({ $0 }) { throw TestFailure.save }
        })
        let original = try await store.configureSyncAccount(
            serverURL: syncURL,
            username: "original",
            deviceID: "phone"
        )
        _ = try await store.follow(podcast)
        failSave.withLock { $0 = true }

        var commitError: Error?
        do {
            _ = try await store.commitSyncBaseline(
                configuration: configuration,
                generation: UUID(),
                subscriptions: .init(add: [], remove: [], timestamp: 1),
                actions: .init(actions: [], serverTimestamp: 1),
                strategy: .useServer,
                activeEpisodeID: nil,
                at: .now,
                validating: {}
            )
        } catch {
            commitError = error
        }
        XCTAssertNotNil(commitError)
        let account = try await store.syncAccount()
        XCTAssertEqual(account, original)
        XCTAssertNotNil(store.podcast(url: podcast.requestedURL))
    }

    @MainActor
    func testRemovingAccountDropsScopedRowsAndRetainsLibrary() async throws {
        let store = try await makeStore()
        _ = try await store.follow(podcast)
        let markersBeforeRemoval = try await store.syncMarkers()
        XCTAssertFalse(markersBeforeRemoval.isEmpty)

        try await store.removeSyncAccount()

        let account = try await store.syncAccount()
        let markers = try await store.syncMarkers()
        let cursors = try await store.podcastActionCursors()
        XCTAssertNil(account)
        XCTAssertTrue(markers.isEmpty)
        XCTAssertTrue(cursors.isEmpty)
        XCTAssertEqual(store.snapshot.podcasts.count, 1)
    }

    @MainActor
    func testProgressOnlySaveDoesNotRepublishLibraryList() async throws {
        let store = try await makeStore()
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let originalList = store.libraryList
        let listChanged = Mutex(false)
        withObservationTracking {
            _ = store.libraryList
        } onChange: {
            listChanged.withLock { $0 = true }
        }

        try await store.setPlayed(episodeID, isPlayed: true)
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 60)
        XCTAssertEqual(store.libraryList, originalList)
        XCTAssertFalse(listChanged.withLock { $0 })

        let second = Podcast(
            requestedURL: URL(string: "https://another.example/feed.xml")!,
            effectiveURL: URL(string: "https://another.example/feed.xml")!,
            title: "Another",
            episodes: []
        )
        _ = try await store.follow(second)
        XCTAssertTrue(listChanged.withLock { $0 }, "The observation must detect an actual library-list change")
    }

    @MainActor
    private func makeStore() async throws -> LibraryStore {
        let store = try await LibraryStore.open(storeURL: storeURL)
        _ = try await store.configureSyncAccount(
            serverURL: syncURL,
            username: "user",
            deviceID: "phone"
        )
        return store
    }

    @MainActor
    private func generation(of store: LibraryStore) async throws -> UUID {
        let account = try await store.syncAccount()
        guard let generation = account?.generation else {
            throw TestFailure.missingAccount
        }
        return generation
    }

    @MainActor
    private func commitRemoteSubscriptions(
        _ store: LibraryStore,
        additions: [URL],
        removals: [URL],
        cursor: Int,
        pulledAt: Date,
        replaceAll: Bool = false,
        preservingUnchangedMarkers: Bool = false,
        explicitlyChangedURLs: [String] = []
    ) async throws -> [FeedID] {
        try await store.commitRemoteSubscriptions(
            additions: additions,
            removals: removals,
            cursor: cursor,
            pulledAt: pulledAt,
            replaceAll: replaceAll,
            preservingUnchangedMarkers: preservingUnchangedMarkers,
            explicitlyChangedURLs: explicitlyChangedURLs,
            expectedGeneration: try await generation(of: store),
            validating: {}
        )
    }

    @MainActor
    private func commitRemoteEpisodeActions(
        _ store: LibraryStore,
        _ actions: [GPodderEpisodeAction],
        cursor: Int,
        pulledAt: Date,
        isFullPull: Bool,
        activeEpisodeID: EpisodeID?
    ) async throws {
        try await store.commitRemoteEpisodeActions(
            actions,
            cursor: cursor,
            pulledAt: pulledAt,
            isFullPull: isFullPull,
            activeEpisodeID: activeEpisodeID,
            expectedGeneration: try await generation(of: store),
            validating: {}
        )
    }

    @MainActor
    private func commitRemotePodcastActions(
        _ store: LibraryStore,
        _ actions: [GPodderEpisodeAction],
        feedID: FeedID,
        cursor: Int,
        pulledAt: Date,
        activeEpisodeID: EpisodeID?
    ) async throws {
        try await store.commitRemotePodcastActions(
            actions,
            feedID: feedID,
            cursor: cursor,
            pulledAt: pulledAt,
            activeEpisodeID: activeEpisodeID,
            expectedGeneration: try await generation(of: store),
            validating: {}
        )
    }

    private var storeURL: URL { directory.appendingPathComponent("library.store") }
    private var syncURL: URL { URL(string: "https://sync.example.com")! }
    private var configuration: GPodderConfiguration {
        GPodderConfiguration(serverURL: syncURL, username: "new", deviceID: "new-phone")
    }

    private var podcast: Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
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
                    duration: 60
                )
            ]
        )
    }

    private func playAction(position: Int) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/one.mp3",
            guid: "one",
            action: "play",
            timestamp: 20,
            position: position,
            total: 60
        )
    }
}

extension LibraryStoreSyncTests {
    @MainActor
    func testRemoteActionsPublishChangedEpisodesAndPositionWithoutDisturbingDeviceState() async throws {
        let store = try await makeStore()
        guard case let .followed(feedID) = try await store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        let deadline = Date(timeIntervalSince1970: 500)
        let playbackSave = store.enqueuePlaybackState(
            current: first,
            position: 12,
            queue: [second],
            rate: 1.5,
            sleepDeadline: deadline,
            sleepEndEpisode: second
        )
        try await playbackSave.value
        try await store.recordDownload(episodeID: second, relativePath: "two.mp3", byteCount: 7)
        let firstAction = playAction(position: 30)
        let secondAction = GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/two.mp3",
            guid: "two",
            action: "play",
            timestamp: 20,
            position: 60,
            total: 60
        )

        try await commitRemoteEpisodeActions(
            store,
            [firstAction, secondAction],
            cursor: 21,
            pulledAt: Date(timeIntervalSince1970: 21),
            isFullPull: false,
            activeEpisodeID: nil
        )
        XCTAssertEqual(store.snapshot.episodes.map(\.id), [first, second])
        XCTAssertEqual(store.episode(id: first)?.progress, 30)
        XCTAssertEqual(store.episode(id: second)?.progress, 60)
        XCTAssertEqual(store.snapshot.current, first)
        XCTAssertEqual(store.snapshot.position, 30)
        XCTAssertEqual(store.snapshot.queue, [second])
        XCTAssertEqual(store.snapshot.downloads[second]?.relativePath, "two.mp3")
        XCTAssertEqual(store.snapshot.rate, 1.5)
        XCTAssertEqual(store.snapshot.sleepDeadline, deadline)
        XCTAssertEqual(store.snapshot.sleepEndEpisode, second)
        XCTAssertEqual(store.snapshot.podcasts.map(\.feedID), [feedID])
        let accountAfterEpisodeActions = try await store.syncAccount()
        XCTAssertEqual(accountAfterEpisodeActions?.actionCursor, 21)

        let snapshotChanged = Mutex(false)
        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            snapshotChanged.withLock { $0 = true }
        }
        try await commitRemotePodcastActions(
            store,
            [firstAction, secondAction],
            feedID: feedID,
            cursor: 22,
            pulledAt: Date(timeIntervalSince1970: 22),
            activeEpisodeID: nil
        )
        XCTAssertFalse(snapshotChanged.withLock { $0 })
        let podcastCursors = try await store.podcastActionCursors()
        XCTAssertEqual(podcastCursors.first?.cursor, 22)

        try await commitRemoteEpisodeActions(
            store,
            [playAction(position: 45)],
            cursor: 23,
            pulledAt: Date(timeIntervalSince1970: 23),
            isFullPull: false,
            activeEpisodeID: first
        )
        XCTAssertFalse(snapshotChanged.withLock { $0 })
        XCTAssertEqual(store.snapshot.position, 30)
        let finalAccount = try await store.syncAccount()
        XCTAssertEqual(finalAccount?.actionCursor, 23)
    }
}

private enum TestFailure: Error {
    case save
    case missingAccount
}
