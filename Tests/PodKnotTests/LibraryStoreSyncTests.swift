import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class LibraryStoreSyncTests: XCTestCase {
    private let serverURL = URL(string: "https://sync.example.com")!
    private let feedURL = URL(string: "https://example.com/feed.xml")!
    private let remoteURL = URL(string: "https://example.net/rss.xml")!
    private var directory: URL!
    private var storeURL: URL { directory.appendingPathComponent("library.store") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    @MainActor
    func testBaselineMergesLocalFollowUnsubscribeAndRemoteOnlyFeedWithoutDeletingListening() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let localOutcome = try await library.follow(localPodcast)
        let localID = try XCTUnwrap(followID(localOutcome))
        let localEpisode = EpisodeID(feedID: localID, guid: "local")
        try await library.setPlayed(localEpisode, isPlayed: true)
        let removedOutcome = try await library.follow(Podcast(
            requestedURL: URL(string: "https://example.org/removed.xml")!,
            effectiveURL: URL(string: "https://example.org/removed.xml")!,
            title: "Removed", episodes: []
        ))
        let removedID = try XCTUnwrap(followID(removedOutcome))
        try await library.unfollow(feedID: removedID)
        let generation = UUID()
        let account = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation,
            credentialKey: "account.\(generation.uuidString).secret", serverKindRaw: "standard",
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(
                add: [remoteURL.absoluteString, "https://example.org/removed.xml"], remove: [], timestamp: 41
            ),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 44),
            activeEpisodeID: nil, at: Date()
        )
        XCTAssertEqual(account.subscriptionCursor, 41)
        XCTAssertEqual(library.snapshot.podcasts.count, 2)
        XCTAssertTrue(library.snapshot.podcasts.contains { $0.feedID == localID })
        XCTAssertFalse(library.snapshot.podcasts.contains { $0.feedID == removedID })
        XCTAssertTrue(try XCTUnwrap(library.episode(id: localEpisode)).isPlayed)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.snapshot.podcasts.count, 2)
        XCTAssertFalse(reopened.snapshot.podcasts.contains { $0.feedID == removedID })
        XCTAssertTrue(try XCTUnwrap(reopened.episode(id: localEpisode)).isPlayed)
    }

    @MainActor
    func testCapturedSubscriptionBatchKeepsImmutableIntentAcrossLaterUnfollow() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followID(followed))
        let generation = UUID()
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation,
            credentialKey: "account.\(generation.uuidString).secret", serverKindRaw: "standard",
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 10),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 10),
            activeEpisodeID: nil, at: Date()
        )
        let pending = try await library.captureSyncBatch(
            domain: .subscriptions, limit: 100, expectedGeneration: generation
        )
        let captured = try XCTUnwrap(pending)
        let capturedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: captured.body) as? [String: [String]])
        XCTAssertEqual(capturedJSON["add"], [feedURL.absoluteString])
        try await library.unfollow(feedID: feedID)
        try await library.markSyncBatchUncertain(batchID: captured.id, expectedGeneration: generation)
        let reopen = try await LibraryStore.open(storeURL: storeURL)
        let batches = try await reopen.syncBatches(expectedGeneration: generation)
        XCTAssertEqual(batches.first?.state, .uncertain)
        try await reopen.acknowledgeSyncBatch(batchID: captured.id, rewrites: [:],
                                              expectedGeneration: generation)
        let pendingNext = try await reopen.captureSyncBatch(
            domain: .subscriptions, limit: 100, expectedGeneration: generation
        )
        let next = try XCTUnwrap(pendingNext)
        let nextJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: next.body) as? [String: [String]])
        XCTAssertEqual(nextJSON["remove"], [feedURL.absoluteString])
        XCTAssertFalse(reopen.snapshot.podcasts.contains { $0.feedID == feedID })
    }

    @MainActor
    func testUnmatchedRemoteActionSurvivesCursorCommitAndAppliesAfterFeedDiscovery() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let generation = UUID()
        let now = Date()
        let actionTime = Int(now.timeIntervalSince1970)
        let action = GPodderEpisodeAction(
            podcast: remoteURL.absoluteString, episode: "https://example.net/episode.mp3",
            guid: "remote", action: "play", timestamp: actionTime,
            position: 300, started: 0, total: 600
        )
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation,
            credentialKey: "account.\(generation.uuidString).secret", serverKindRaw: "standard",
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [remoteURL.absoluteString], remove: [], timestamp: 12),
            actions: GPodderEpisodeActionPullResult(
                actions: [action], serverTimestamp: 22, responseServerTime: now.addingTimeInterval(30)
            ), activeEpisodeID: nil, at: now
        )
        let reopen = try await LibraryStore.open(storeURL: storeURL)
        let feedID = try XCTUnwrap(reopen.snapshot.podcasts.first?.feedID)
        XCTAssertTrue(reopen.snapshot.episodes.isEmpty)
        try await reopen.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(Podcast(
                requestedURL: remoteURL, effectiveURL: remoteURL, title: "Remote",
                episodes: [Episode(guid: "remote", title: "Episode",
                                   enclosureURL: URL(string: "https://example.net/episode.mp3")!, duration: 600)]
            ), FeedResponseMetadata()), at: now, alertsAuthorized: false
        )
        let episodeID = EpisodeID(feedID: feedID, guid: "remote")
        XCTAssertEqual(reopen.episode(id: episodeID)?.progress, 300)
        let persisted = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(persisted.episode(id: episodeID)?.progress, 300)
    }

    @MainActor
    func testPlayedActionCarriesAccountDeviceAndCompletedDuration() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followID(followed))
        let generation = UUID()
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation,
            credentialKey: "account.\(generation.uuidString).secret", serverKindRaw: "standard",
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: Date()
        )
        try await library.setPlayed(EpisodeID(feedID: feedID, guid: "local"), isPlayed: true)
        let pending = try await library.captureSyncBatch(
            domain: .playback, limit: 100, expectedGeneration: generation
        )
        let batch = try XCTUnwrap(pending)
        let actions = try XCTUnwrap(JSONSerialization.jsonObject(with: batch.body) as? [[String: Any]])
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions.first?["device"] as? String, "phone")
        XCTAssertEqual(actions.first?["position"] as? Int, 80)
        XCTAssertEqual(actions.first?["guid"] as? String, "local")

        try await library.acknowledgeSyncBatch(
            batchID: batch.id, rewrites: [:], expectedGeneration: generation
        )
        try await library.setPlayed(EpisodeID(feedID: feedID, guid: "local"), isPlayed: false)
        let pendingResetBatch = try await library.captureSyncBatch(
            domain: .playback, limit: 100, expectedGeneration: generation
        )
        let resetBatch = try XCTUnwrap(pendingResetBatch)
        let resetActions = try XCTUnwrap(
            JSONSerialization.jsonObject(with: resetBatch.body) as? [[String: Any]]
        )
        XCTAssertEqual(resetActions.count, 1)
        XCTAssertEqual(resetActions.first?["action"] as? String, "play")
        XCTAssertEqual(resetActions.first?["position"] as? Int, 0)
        XCTAssertEqual(resetActions.first?["total"] as? Int, 80)
    }

    @MainActor
    func testFeedNotificationBaselineIsSilentAndOnlyNewGUIDEligible() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followID(followed))
        try await library.setNotificationsEnabled(true, for: feedID)
        let time = Date()
        try await library.commitFeedRefresh(feedID: feedID,
            outcome: .modified(localPodcast, FeedResponseMetadata()), at: time, alertsAuthorized: true)
        let initial = try await library.pendingNotificationCandidates()
        XCTAssertTrue(initial.isEmpty)
        let next = Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Local",
            episodes: localPodcast.episodes + [Episode(
                guid: "new", title: "Brand new",
                enclosureURL: URL(string: "https://example.com/new.mp3")!, duration: 80
            )]
        )
        try await library.commitFeedRefresh(feedID: feedID,
            outcome: .modified(next, FeedResponseMetadata()), at: time.addingTimeInterval(3600),
            alertsAuthorized: true)
        let candidates = try await library.pendingNotificationCandidates()
        XCTAssertEqual(candidates.map(\.episodeID.guid), ["new"])
        try await library.unfollow(feedID: feedID)
        let eligible = try await library.notificationEligibility(id: candidates[0].episodeID)
        XCTAssertFalse(eligible)
    }

    private var configuration: GPodderConfiguration {
        GPodderConfiguration(serverURL: serverURL, username: "listener", deviceID: "phone")
    }
    private var localPodcast: Podcast {
        Podcast(requestedURL: feedURL, effectiveURL: feedURL, title: "Local", episodes: [
            Episode(guid: "local", title: "Local episode",
                    enclosureURL: URL(string: "https://example.com/local.mp3")!, duration: 80)
        ])
    }
    private func followID(_ outcome: FollowOutcome) -> FeedID? {
        switch outcome {
        case .followed(let id), .alreadyFollowing(let id): id
        }
    }
}
