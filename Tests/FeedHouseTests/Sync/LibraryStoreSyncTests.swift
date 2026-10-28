import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class LibraryStoreSyncTests: XCTestCase {
    private let serverURL = URL(string: "https://sync.example.com")!
    private let feedURL = URL(string: "https://example.com/feed.xml")!
    private let remoteURL = URL(string: "https://example.net/rss.xml")!
    private var storeURL: URL!

    override func setUpWithError() throws {
        storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
    }

    @MainActor
    func testBaselineMergesLocalFollowUnsubscribeAndRemoteOnlyFeedWithoutDeletingListening() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let localOutcome = try await library.follow(localPodcast)
        let localID = try XCTUnwrap(localOutcome.newFeedID)
        let localEpisode = EpisodeID(feedID: localID, guid: "local")
        try await library.setPlayed(localEpisode, isPlayed: true)
        let removedOutcome = try await library.follow(Podcast(
            requestedURL: URL(string: "https://example.org/removed.xml")!,
            effectiveURL: URL(string: "https://example.org/removed.xml")!,
            title: "Removed", episodes: []
        ))
        let removedID = try XCTUnwrap(removedOutcome.newFeedID)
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
        XCTAssertEqual(library.podcasts.count, 2)
        XCTAssertTrue(library.podcasts.contains { $0.feedID == localID })
        XCTAssertFalse(library.podcasts.contains { $0.feedID == removedID })
        XCTAssertTrue(try XCTUnwrap(library.episode(id: localEpisode)).isPlayed)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.podcasts.count, 2)
        XCTAssertFalse(reopened.podcasts.contains { $0.feedID == removedID })
        XCTAssertTrue(try XCTUnwrap(reopened.episode(id: localEpisode)).isPlayed)
    }

    @MainActor
    func testCapturedSubscriptionBatchKeepsImmutableIntentAcrossLaterUnfollow() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followed.newFeedID)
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
        let feedID = try XCTUnwrap(followed.newFeedID)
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
        XCTAssertEqual(resetActions.first?["started"] as? Int, 0)
        XCTAssertEqual(resetActions.first?["total"] as? Int, 80)
    }

    /// Connecting keeps what the listener already has here: a newer remote partial position cannot reopen an
    /// episode finished locally, and the queue, downloads and local-only follows all survive the baseline.
    @MainActor
    func testBaselineKeepsLocalCompletionQueueDownloadsAndLocalOnlyFollows() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let feedID = try await library.followNew(Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Local", episodes: ["one", "two", "three"].map {
                Episode(guid: $0, title: $0, enclosureURL: URL(string: "https://example.com/\($0).mp3")!, duration: 1_400)
            }
        ))
        let localOnlyURL = URL(string: "https://example.org/local-only.xml")!
        let localOnly = try await library.followNew(Podcast(
            requestedURL: localOnlyURL, effectiveURL: localOnlyURL, title: "Local Only", episodes: []
        ))
        let played = EpisodeID(feedID: feedID, guid: "one")
        let queued = [EpisodeID(feedID: feedID, guid: "two"), EpisodeID(feedID: feedID, guid: "three")]
        try await library.setPlayed(played, isPlayed: true)
        try await library.setQueue(queued)
        try await library.recordDownload(episodeID: queued[0], relativePath: "two.mp3", byteCount: 1_024)
        let generation = UUID()
        let newer = 1_893_456_000 // 2030, later than the local completion
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation, credentialKey: "keep-local",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(
                add: [feedURL.absoluteString, "https://example.org/unavailable.xml"], remove: [], timestamp: 1
            ),
            actions: GPodderEpisodeActionPullResult(actions: [GPodderEpisodeAction(
                podcast: feedURL.absoluteString, episode: "https://example.com/one.mp3", guid: "one",
                action: "play", timestamp: newer, position: 420, started: 1, total: 1_400, device: "server-device"
            )], serverTimestamp: 2, responseServerTime: Date()),
            activeEpisodeID: nil, at: Date()
        )

        for store in [library, try await LibraryStore.open(storeURL: storeURL)] {
            XCTAssertTrue(try XCTUnwrap(store.episode(id: played)).isPlayed)
            XCTAssertEqual(store.session.queue, queued)
            XCTAssertNotNil(store.episode(id: queued[0])?.download)
            XCTAssertNotNil(store.podcast(feedID: localOnly))
        }
    }

    @MainActor
    func testRemoteOrderingSurvivesInboxHydrationAndPersistsLatestPlayback() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let generation = UUID()
        let now = Date()
        let second = Int(now.timeIntervalSince1970) - 120
        let actions = [
            GPodderEpisodeAction(podcast: remoteURL.absoluteString,
                                 episode: "https://example.net/episode.mp3", guid: "remote",
                                 action: "play", timestamp: second + 10, position: 42,
                                 started: 0, total: 600),
            GPodderEpisodeAction(podcast: remoteURL.absoluteString,
                                 episode: "https://example.net/episode.mp3", guid: "remote",
                                 action: "play", timestamp: second, position: 18,
                                 started: 0, total: 600)
        ]
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation, credentialKey: "ordering",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [remoteURL.absoluteString],
                                                          remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: actions + [actions[0]], serverTimestamp: 2,
                                                    responseServerTime: now),
            activeEpisodeID: nil, at: now
        )
        let feedID = try XCTUnwrap(library.podcasts.first?.feedID)
        try await library.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(Podcast(
                requestedURL: remoteURL, effectiveURL: remoteURL, title: "Remote",
                episodes: [Episode(guid: "remote", title: "Episode",
                                   enclosureURL: URL(string: "https://example.net/episode.mp3")!, duration: 600)]
            ), FeedResponseMetadata()), at: now, alertsAuthorized: false
        )
        let id = EpisodeID(feedID: feedID, guid: "remote")
        XCTAssertEqual(library.episode(id: id)?.progress, 42)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: id)?.progress, 42)
    }

    @MainActor
    func testCanonicalRewritePublishesEpisodeAndFeedURLsImmediately() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let generation = UUID()
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation, credentialKey: "rewrite",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: Date()
        )
        let captured = try await library.captureSyncBatch(
            domain: .subscriptions, limit: 100, expectedGeneration: generation
        )
        let batch = try XCTUnwrap(captured)
        let rewrittenFeed = "https://example.com/canonical.xml"
        try await library.acknowledgeSyncBatch(
            batchID: batch.id, rewrites: [feedURL.absoluteString: rewrittenFeed],
            expectedGeneration: generation
        )
        XCTAssertEqual(library.podcast(feedID: feedID)?.effectiveURL.absoluteString, rewrittenFeed)
        XCTAssertEqual(library.libraryList.podcasts.first?.effectiveURL.absoluteString, rewrittenFeed)
        let episodeID = EpisodeID(feedID: feedID, guid: "local")
        try await library.setPlayed(episodeID, isPlayed: true)
        let capturedPlayback = try await library.captureSyncBatch(
            domain: .playback, limit: 100, expectedGeneration: generation
        )
        let playback = try XCTUnwrap(capturedPlayback)
        let rewrittenEpisode = "https://example.com/canonical.mp3"
        try await library.acknowledgeSyncBatch(
            batchID: playback.id, rewrites: ["https://example.com/local.mp3": rewrittenEpisode],
            expectedGeneration: generation
        )
        XCTAssertEqual(library.episode(id: episodeID)?.enclosureURL.absoluteString, rewrittenEpisode)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: episodeID)?.enclosureURL.absoluteString, rewrittenEpisode)
    }

    @MainActor
    func testModifiedFeedKeepsActivePassDeferredUntilPlaybackBoundary() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "local")
        let selected = try await library.selectPlaybackEpisode(id)
        let selection = try XCTUnwrap(selected)
        let now = Date()
        let metadata = PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)
        try await library.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 35, mediaDuration: 80, occurredAt: now,
            reason: .periodic
        ), metadata: metadata).value
        let originalPass = try XCTUnwrap(library.episode(id: id)).listening.passID
        let generation = UUID()
        let action = GPodderEpisodeAction(
            podcast: feedURL.absoluteString, episode: "https://example.com/local.mp3",
            guid: "local", action: "play", timestamp: Int(now.timeIntervalSince1970) + 60,
            position: 0, started: 0, total: 80
        )
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation, credentialKey: "boundary",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [feedURL.absoluteString],
                                                          remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [action], serverTimestamp: 2,
                                                    responseServerTime: now.addingTimeInterval(60)),
            activeEpisodeID: id, at: now
        )
        XCTAssertEqual(library.episode(id: id)?.listening.passID, originalPass)
        try await library.commitFeedRefresh(
            feedID: feedID, outcome: .modified(localPodcast, FeedResponseMetadata()),
            at: now.addingTimeInterval(1), alertsAuthorized: false
        )
        XCTAssertEqual(library.episode(id: id)?.progress, 35)
        XCTAssertEqual(library.episode(id: id)?.listening.passID, originalPass)
        try await library.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 35, mediaDuration: 80, occurredAt: now.addingTimeInterval(2),
            reason: .pause
        ), metadata: metadata).value
        XCTAssertEqual(library.episode(id: id)?.progress, 0)
        XCTAssertNotEqual(library.episode(id: id)?.listening.passID, originalPass)
    }

    // MARK: Download and delete file actions

    @MainActor
    private func connect(_ library: LibraryStore, kind: String = "standard") async throws -> UUID {
        let generation = UUID()
        _ = try await library.commitSyncBaseline(
            configuration: configuration, generation: generation,
            credentialKey: "account.\(generation.uuidString).secret", serverKindRaw: kind,
            actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: Date()
        )
        return generation
    }

    @MainActor
    private func playbackActions(_ library: LibraryStore, _ generation: UUID)
        async throws -> (id: UUID, actions: [[String: Any]])? {
        guard let batch = try await library.captureSyncBatch(
            domain: .playback, limit: 100, expectedGeneration: generation
        ) else { return nil }
        let actions = try XCTUnwrap(JSONSerialization.jsonObject(with: batch.body) as? [[String: Any]])
        return (batch.id, actions)
    }

    @MainActor
    func testDownloadThenRemovalQueuesCoalescedFileActionsWithoutTouchingListening() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followed.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "local")
        let generation = try await connect(library)
        let before = try XCTUnwrap(library.episode(id: id)).listening

        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 5)
        let first = try await playbackActions(library, generation)
        let download = try XCTUnwrap(first)
        XCTAssertEqual(download.actions.count, 1)
        XCTAssertEqual(download.actions.first?["action"] as? String, "download")
        XCTAssertEqual(download.actions.first?["device"] as? String, "phone")
        XCTAssertEqual(download.actions.first?["guid"] as? String, "local")
        let stamp = try XCTUnwrap(download.actions.first?["timestamp"] as? String)
        XCTAssertNotNil(
            stamp.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$"#, options: .regularExpression),
            "timestamp must be plain UTC without a zone suffix: \(stamp)"
        )
        try await library.acknowledgeSyncBatch(batchID: download.id, rewrites: [:], expectedGeneration: generation)
        let afterAck = try await playbackActions(library, generation)
        XCTAssertNil(afterAck)

        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 5)
        try await library.removeDownload(episodeID: id)
        try await library.recordDownload(episodeID: id, relativePath: "d/local2", byteCount: 6)
        try await library.removeDownload(episodeID: id)
        let second = try await playbackActions(library, generation)
        let removal = try XCTUnwrap(second)
        XCTAssertEqual(removal.actions.map { $0["action"] as? String }, ["delete"])
        XCTAssertEqual(removal.actions.first?["device"] as? String, "phone")

        let after = try XCTUnwrap(library.episode(id: id)).listening
        XCTAssertEqual(after, before)
    }

    @MainActor
    func testFileActionBatchesNeverExceedTheActionLimitAndCoverEveryEpisodeOnce() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let guids = (0..<60).map { "ep\($0)" }
        let followed = try await library.follow(Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Many",
            episodes: guids.map {
                Episode(guid: $0, title: $0, enclosureURL: URL(string: "https://example.com/\($0).mp3")!,
                        duration: 80)
            }
        ))
        let feedID = try XCTUnwrap(followed.newFeedID)
        let generation = try await connect(library)
        for guid in guids {
            try await library.setPlayed(EpisodeID(feedID: feedID, guid: guid), isPlayed: true)
        }
        while let listening = try await playbackActions(library, generation) {
            try await library.acknowledgeSyncBatch(
                batchID: listening.id, rewrites: [:], expectedGeneration: generation
            )
        }
        for guid in guids {
            try await library.recordDownload(
                episodeID: EpisodeID(feedID: feedID, guid: guid), relativePath: "d/\(guid)", byteCount: 1
            )
        }
        var downloaded: [String] = []
        var batches = 0
        while let batch = try await playbackActions(library, generation) {
            batches += 1
            XCTAssertLessThanOrEqual(batch.actions.count, 100)
            for (index, action) in batch.actions.enumerated() where action["action"] as? String == "download" {
                let guid = try XCTUnwrap(action["guid"] as? String)
                downloaded.append(guid)
                XCTAssertLessThan(index + 1, batch.actions.count)
                let next = batch.actions[index + 1]
                XCTAssertEqual(next["action"] as? String, "play")
                XCTAssertEqual(next["guid"] as? String, guid)
            }
            try await library.acknowledgeSyncBatch(
                batchID: batch.id, rewrites: [:], expectedGeneration: generation
            )
        }
        XCTAssertGreaterThan(batches, 1)
        XCTAssertEqual(downloaded.sorted(), guids.sorted())
    }

    @MainActor
    func testNoFileActionWithoutStandardAccountOrSubscription() async throws {
        // No account.
        let bare = try await LibraryStore.open(inMemory: true)
        let bareFollowed = try await bare.follow(localPodcast)
        let bareFeed = try XCTUnwrap(bareFollowed.newFeedID)
        let bareID = EpisodeID(feedID: bareFeed, guid: "local")
        try await bare.recordDownload(episodeID: bareID, relativePath: "d/local", byteCount: 1)
        try await bare.removeDownload(episodeID: bareID)
        let connectedLater = try await connect(bare)
        let none = try await playbackActions(bare, connectedLater)
        XCTAssertNil(none)

        // Nextcloud account.
        let nextcloud = try await LibraryStore.open(inMemory: true)
        let ncFollowed = try await nextcloud.follow(localPodcast)
        let ncFeed = try XCTUnwrap(ncFollowed.newFeedID)
        let ncID = EpisodeID(feedID: ncFeed, guid: "local")
        let ncGeneration = try await connect(nextcloud, kind: "nextcloud")
        try await nextcloud.recordDownload(episodeID: ncID, relativePath: "d/local", byteCount: 1)
        let ncNone = try await playbackActions(nextcloud, ncGeneration)
        XCTAssertNil(ncNone)

        // Unsubscribed podcast and an unchanged path.
        let library = try await LibraryStore.open(inMemory: true)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followed.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "local")
        let generation = try await connect(library)
        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 1)
        let queued = try await playbackActions(library, generation)
        let batch = try XCTUnwrap(queued)
        try await library.acknowledgeSyncBatch(batchID: batch.id, rewrites: [:], expectedGeneration: generation)
        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 1)
        let same = try await playbackActions(library, generation)
        XCTAssertNil(same)
        try await library.removeDownload(episodeID: id)
        let removed = try await playbackActions(library, generation)
        let removal = try XCTUnwrap(removed)
        try await library.acknowledgeSyncBatch(batchID: removal.id, rewrites: [:], expectedGeneration: generation)
        try await library.unfollow(feedID: feedID)
        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 1)
        let unsubscribed = try await playbackActions(library, generation)
        XCTAssertNil(unsubscribed)
    }

    @MainActor
    func testFileActionReassertsListeningStateAndIsRemovedOnAcknowledge() async throws {
        let library = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await library.follow(localPodcast)
        let feedID = try XCTUnwrap(followed.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "local")
        let otherOutcome = try await library.follow(Podcast(
            requestedURL: remoteURL, effectiveURL: remoteURL, title: "Other", episodes: [
                Episode(guid: "fresh", title: "Fresh",
                        enclosureURL: URL(string: "https://example.net/fresh.mp3")!, duration: 60)
            ]
        ))
        let untouchedFeed = try XCTUnwrap(otherOutcome.newFeedID)
        let untouched = EpisodeID(feedID: untouchedFeed, guid: "fresh")
        let generation = try await connect(library)

        let selected = try await library.selectPlaybackEpisode(id)
        let selection = try XCTUnwrap(selected)
        let metadata = PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)
        try await library.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 35, mediaDuration: 80,
            occurredAt: Date().addingTimeInterval(-10), reason: .pause
        ), metadata: metadata).value
        let listening = try await playbackActions(library, generation)
        let listeningBatch = try XCTUnwrap(listening)
        try await library.acknowledgeSyncBatch(
            batchID: listeningBatch.id, rewrites: [:], expectedGeneration: generation
        )

        try await library.recordDownload(episodeID: id, relativePath: "d/local", byteCount: 1)
        try await library.recordDownload(episodeID: untouched, relativePath: "d/fresh", byteCount: 1)
        let captured = try await playbackActions(library, generation)
        let batch = try XCTUnwrap(captured)
        let local = batch.actions.filter { $0["guid"] as? String == "local" }
        XCTAssertEqual(local.map { $0["action"] as? String }, ["download", "play"])
        XCTAssertEqual(local.last?["position"] as? Int, 35)
        XCTAssertEqual(local.last?["total"] as? Int, 80)
        XCTAssertEqual(local.last?["device"] as? String, "phone")
        let fresh = batch.actions.filter { $0["guid"] as? String == "fresh" }
        XCTAssertEqual(fresh.map { $0["action"] as? String }, ["download"])

        try await library.acknowledgeSyncBatch(batchID: batch.id, rewrites: [:], expectedGeneration: generation)
        let drained = try await playbackActions(library, generation)
        XCTAssertNil(drained)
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
}
