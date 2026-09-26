import Foundation
import XCTest
import Dispatch
import Synchronization
@testable import PodKnot
import PodKnotCore

final class GPodderSyncServiceTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var secrets: ServiceSecrets!
    private var clock: ServiceClock!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "GPodderSyncServiceTests.\(UUID().uuidString)"
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        secrets = ServiceSecrets()
        clock = ServiceClock(Date(timeIntervalSince1970: 1_000))
        ServiceRSSURLProtocol.removeAll()
    }

    override func tearDownWithError() throws {
        ServiceRSSURLProtocol.removeAll()
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    func testConnectPullsCandidateBaselineBeforeCommitAndRetainsTransport() async throws {
        let remoteURL = URL(string: "https://remote.example/feed.xml")!
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [remoteURL.absoluteString], remove: [], timestamp: 4),
            fullActions: .init(actions: [], serverTimestamp: 5)
        )
        let box = TransportFactoryBox(defaultTransport: transport)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: box)

        await service.connect(
            serverURL: syncURL,
            username: "alice",
            secret: "secret",
            strategy: .useServer
        )
        await service.syncNow()

        XCTAssertTrue(service.isConnected)
        XCTAssertNotNil(library.podcast(url: remoteURL))
        XCTAssertEqual(box.creationCount, 1)
        let events = await transport.events
        XCTAssertEqual(Array(events.prefix(3)), [.testConnection, .currentSubscriptions, .pullActions(.full)])
        XCTAssertEqual(events.filter { $0 == .currentSubscriptions }.count, 2)
        XCTAssertEqual(events.filter { $0 == .pullActions(.full) }.count, 2)
    }
    @MainActor
    func testStandardTimestampZeroSnapshotBootstrapsDeltaCursor() async throws {
        let snapshotURL = podcast.requestedURL
        let deltaURL = URL(string: "https://delta.example/feed.xml")!
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [snapshotURL.absoluteString], remove: [], timestamp: 0),
            subscriptionDelta: .init(
                add: [deltaURL.absoluteString],
                remove: [snapshotURL.absoluteString],
                timestamp: 8
            )
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.follow(podcast)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))

        await connect(service)

        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        XCTAssertEqual(account.subscriptionCursor, 8)
        let hydrationCandidates = try await library.hydrationCandidates(now: clock.value)
        XCTAssertFalse(hydrationCandidates.contains { $0.url == snapshotURL })
        XCTAssertTrue(hydrationCandidates.contains { $0.url == deltaURL })
        let startupEvents = await transport.events
        XCTAssertEqual(
            Array(startupEvents.prefix(3)),
            [.testConnection, .currentSubscriptions, .incrementalSubscriptions(0)]
        )

        await transport.clearEvents()
        await service.pullSubscriptions()

        let nextEvents = await transport.events
        XCTAssertEqual(nextEvents, [.incrementalSubscriptions(8)])
    }
    @MainActor
    func testConnectedStartupDoesNotRefetchFeedAfterRetryAfter() async throws {
        let remoteURL = URL(string: "https://remote.example/feed.xml")!
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [remoteURL.absoluteString], remove: [], timestamp: 4)
        )
        let requestCount = ServiceRequestCounter()
        ServiceRSSURLProtocol.handler = { request in
            requestCount.record()
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: ["Retry-After": "120"]
                )!,
                Data()
            )
        }
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: transport)
        )

        await service.connect(
            serverURL: syncURL,
            username: "alice",
            secret: "secret",
            strategy: .useServer
        )
        await service.syncStartup()

        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(requestCount.count, 1)
        let hydrationCandidates = try await library.hydrationCandidates(now: clock.value)
        XCTAssertTrue(hydrationCandidates.isEmpty)
    }
    @MainActor
    func testConnectedStartupRefreshesStaleCachedFeedsOnly() async throws {
        let stalePodcast = podcast
        let freshPodcast = Podcast(
            requestedURL: URL(string: "https://fresh.example/feed.xml")!,
            effectiveURL: URL(string: "https://fresh.example/feed.xml")!,
            title: "Fresh Cached",
            episodes: []
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(staleID) = try await library.applyRemoteFollow(stalePodcast) else {
            return XCTFail("Expected a stale feed")
        }
        guard case let .followed(freshID) = try await library.applyRemoteFollow(freshPodcast) else {
            return XCTFail("Expected a fresh feed")
        }
        try await library.commitFeedNotModified(
            feedID: freshID,
            metadata: FeedResponseMetadata(cacheExpiration: clock.value.addingTimeInterval(3_600))
        )
        try await library.configureSyncAccount(serverURL: syncURL, username: "alice", deviceID: "test-device")
        try await stateStore.saveCredentials(password: "secret", appToken: nil)

        let requests = ServiceRequestCounter()
        ServiceRSSURLProtocol.handler = { request in
            requests.record()
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Cache-Control": "max-age=600"]
                )!,
                Data("""
                <rss version="2.0"><channel><title>Refreshed Show</title><item><guid>one</guid><title>One</title><enclosure url="https://example.com/one.mp3" type="audio/mpeg"/></item></channel></rss>
                """.utf8)
            )
        }
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(
                add: [stalePodcast.requestedURL.absoluteString, freshPodcast.requestedURL.absoluteString],
                remove: [],
                timestamp: 4
            )
        )
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: transport)
        )

        await service.restore()
        await service.syncStartup()

        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(library.podcast(feedID: staleID)?.title, "Refreshed Show")
        XCTAssertEqual(library.podcast(feedID: freshID)?.title, "Fresh Cached")
        clock.value = clock.value.addingTimeInterval(601)
        await service.syncPodcast(staleID)
        XCTAssertEqual(requests.count, 2)
    }
    @MainActor
    func testHydrationBackfillWaitsForPlaybackWorkerBeforeApplyingNewerActions() async throws {
        let feedURL = URL(string: "https://remote.example/feed.xml")!
        let enclosureURL = URL(string: "https://remote.example/one.mp3")!
        let older = GPodderEpisodeAction(
            podcast: feedURL.absoluteString,
            episode: enclosureURL.absoluteString,
            guid: "one",
            action: "play",
            timestamp: 10,
            position: 10,
            total: 100
        )
        let newer = GPodderEpisodeAction(
            podcast: feedURL.absoluteString,
            episode: enclosureURL.absoluteString,
            guid: "one",
            action: "play",
            timestamp: 20,
            position: 40,
            total: 100
        )
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [feedURL.absoluteString], remove: [], timestamp: 1),
            fullActions: .init(actions: [older], serverTimestamp: 5),
            podcastActions: [newer],
            holdFirstActionPull: true
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        try await library.configureSyncAccount(serverURL: syncURL, username: "alice", deviceID: "phone")
        try await stateStore.saveCredentials(password: "secret", appToken: nil)
        ServiceRSSURLProtocol.handler = { request in
            (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data("""
                <rss version="2.0"><channel><title>Hydrated</title><item><guid>one</guid><title>One</title><enclosure url="https://remote.example/one.mp3" type="audio/mpeg"/></item></channel></rss>
                """.utf8)
            )
        }
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await service.restore()

        let startup = Task { await service.syncStartup() }
        await transport.waitForFirstActionPull()
        for _ in 0..<500 where library.podcast(url: feedURL)?.title != "Hydrated" {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(library.podcast(url: feedURL)?.title, "Hydrated")
        let feedID = try XCTUnwrap(library.podcast(url: feedURL)?.feedID)
        let concurrentPullStarted = await transport.waitForConcurrentActionPull()
        XCTAssertFalse(concurrentPullStarted)
        if concurrentPullStarted {
            for _ in 0..<500 where library.episode(id: EpisodeID(feedID: feedID, guid: "one"))?.progress != 40 {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await transport.releaseFirstActionPull()
        await startup.value

        let maxConcurrentActionPulls = await transport.maxConcurrentActionPulls
        XCTAssertEqual(maxConcurrentActionPulls, 1)
        XCTAssertEqual(library.episode(id: EpisodeID(feedID: feedID, guid: "one"))?.progress, 40)
    }




    @MainActor
    func testFailedReplacementLeavesOldAccountAndSecretUntouched() async throws {
        let oldTransport = RecordingTransport(capabilities: standardCapabilities)
        let failingTransport = RecordingTransport(
            capabilities: standardCapabilities,
            connectionError: ServiceFailure.connection
        )
        let box = TransportFactoryBox(defaultTransport: oldTransport, byUsername: ["bob": failingTransport])
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: box)
        await service.connect(
            serverURL: syncURL,
            username: "alice",
            secret: "old-secret",
            strategy: .useServer
        )
        let storedOldAccount = try await library.syncAccount()
        let oldAccount = try XCTUnwrap(storedOldAccount)

        await service.connect(
            serverURL: URL(string: "https://other.example.com")!,
            username: "bob",
            secret: "new-secret",
            strategy: .useServer
        )

        let credentials = try await stateStore.credentials()
        let currentAccount = try await library.syncAccount()
        XCTAssertEqual(currentAccount, oldAccount)
        XCTAssertEqual(credentials.password, "old-secret")
        XCTAssertEqual(service.configuration?.username, "alice")
        XCTAssertTrue(service.isConnected)
    }

    @MainActor
    func testBaselineSaveFailureRestoresPreviousCredentials() async throws {
        try await stateStore.saveCredentials(password: "old-secret", appToken: "old-token")
        let saveControl = ServiceSaveControl()
        let library = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            if saveControl.shouldFail { throw ServiceFailure.save }
        })
        _ = try await library.configureSyncAccount(serverURL: syncURL, username: "old", deviceID: "old-phone")
        saveControl.setFailing(true)
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))

        await service.connect(
            serverURL: syncURL,
            username: "new",
            secret: "new-secret",
            strategy: .useServer
        )

        let restoredCredentials = try await stateStore.credentials()
        XCTAssertEqual(
            restoredCredentials,
            GPodderCredentials(password: "old-secret", appToken: "old-token")
        )
        let accountAfterFailedSave = try await library.syncAccount()
        XCTAssertEqual(accountAfterFailedSave?.username, "old")
        XCTAssertFalse(service.isConnected)
    }

    @MainActor
    func testCredentialRollbackFailureClearsAccountAndSurfacesCriticalError() async throws {
        try await stateStore.saveCredentials(password: "old-secret", appToken: "old-token")
        let saveControl = ServiceSaveControl()
        let library = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            if saveControl.shouldFail { throw ServiceFailure.save }
        })
        _ = try await library.configureSyncAccount(serverURL: syncURL, username: "old", deviceID: "old-phone")
        saveControl.failNextSave()
        secrets.failNextSet(of: "old-secret")
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: RecordingTransport(capabilities: standardCapabilities))
        )

        await service.connect(
            serverURL: syncURL,
            username: "new",
            secret: "new-secret",
            strategy: .useServer
        )

        let credentials = try await stateStore.credentials()
        let accountAfterRollback = try await library.syncAccount()
        XCTAssertNil(accountAfterRollback)
        XCTAssertEqual(credentials, GPodderCredentials(password: nil, appToken: nil))
        XCTAssertFalse(service.isConnected)
        XCTAssertTrue(service.errorMessage?.contains("CRITICAL") == true)
    }
    @MainActor
    func testFailedSecondCredentialWriteAndRollbackCannotSyncOldAccount() async throws {
        try await stateStore.saveCredentials(password: "old-secret", appToken: "old-token")
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.configureSyncAccount(serverURL: syncURL, username: "old", deviceID: "old-phone")
        let oldTransport = RecordingTransport(capabilities: standardCapabilities)
        let newTransport = RecordingTransport(capabilities: standardCapabilities)
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: newTransport, byUsername: ["old": oldTransport])
        )
        await service.restore()
        XCTAssertTrue(service.isConnected)
        secrets.failNextRemove(of: "appToken")
        secrets.failNextSet(of: "old-secret")

        await service.connect(
            serverURL: syncURL,
            username: "new",
            secret: "new-secret",
            strategy: .useServer
        )

        let accountAfterRollback = try await library.syncAccount()
        XCTAssertNil(accountAfterRollback)
        XCTAssertFalse(service.isConnected)
        XCTAssertTrue(service.errorMessage?.contains("CRITICAL") == true)
        let eventsBeforeSync = await oldTransport.events
        await service.syncNow()
        let eventsAfterSync = await oldTransport.events
        XCTAssertEqual(eventsAfterSync, eventsBeforeSync)
    }

    @MainActor
    func testSubscriptionCyclePullsBeforePush() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service)
        await transport.clearEvents()

        _ = try await library.follow(podcast)
        await service.pushSubscriptions()

        let events = await transport.events
        let currentPull = try XCTUnwrap(events.firstIndex { $0 == .currentSubscriptions })
        let deltaPull = try XCTUnwrap(events.firstIndex { $0 == .incrementalSubscriptions(0) })
        let push = try XCTUnwrap(events.firstIndex { if case .pushSubscriptions = $0 { true } else { false } })
        XCTAssertLessThan(currentPull, push)
        XCTAssertLessThan(deltaPull, push)
        guard case let .pushSubscriptions(add, remove) = events[push] else {
            return XCTFail("Expected subscription marker push")
        }
        XCTAssertEqual(add, [podcast.requestedURL.absoluteString])
        XCTAssertTrue(remove.isEmpty)
        XCTAssertEqual(events.filter { if case .pushSubscriptions = $0 { true } else { false } }.count, 1)
        let markersAfterPush = try await library.syncMarkers()
        XCTAssertTrue(markersAfterPush.isEmpty)
    }

    @MainActor
    func testBackgroundSyncReportsFailedSubscriptionPull() async throws {
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [], remove: [], timestamp: 4)
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service)
        await transport.failNextSubscriptionPull()

        do {
            try await service.syncInBackground()
            XCTFail("A failed subscription pull must not complete the background task successfully")
        } catch ServiceFailure.connection {
        }
        let account = try await library.syncAccount()
        XCTAssertEqual(account?.subscriptionCursor, 4)
    }

    @MainActor
    func testPlaybackResetPushesPlayActionAtZero() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.applyRemoteFollow(podcast)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)
        let feedID = try XCTUnwrap(library.podcast(url: podcast.requestedURL)?.feedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try await library.setPlayback(current: episodeID, position: 15)
        await service.pushPlayback()
        await transport.clearEvents()

        try await library.setPlayed(episodeID, isPlayed: false)
        await service.pushPlayback()

        let actions = await transport.pushedActions
        XCTAssertEqual(actions.last?.action, "play")
        XCTAssertEqual(actions.last?.position, 0)
    }

    @MainActor
    func testPlaybackNearEndUploadsCompletedPositionWithoutChangingLocalProgress() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.applyRemoteFollow(podcast)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)
        let feedID = try XCTUnwrap(library.podcast(url: podcast.requestedURL)?.feedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")

        try await library.setPlayback(current: episodeID, position: 40)
        await service.pushPlayback()

        try await library.setPlayback(current: episodeID, position: 58.4)
        await service.pushPlayback()

        XCTAssertEqual(library.episode(id: episodeID)?.progress, 58.4)
        let pushedActions = await transport.pushedActions
        XCTAssertEqual(pushedActions.map(\.action), ["play", "play"])
        XCTAssertEqual(pushedActions.map(\.position), [40, 60])
        XCTAssertEqual(pushedActions.map(\.total), [60, 60])

        try await library.setPlayed(episodeID, isPlayed: true)
        await service.pushPlayback()
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 60)
        let afterMarkPlayed = await transport.pushedActions
        XCTAssertEqual(afterMarkPlayed.count, 3)
        XCTAssertEqual(afterMarkPlayed.last?.position, 60)
    }

    @MainActor
    func testPlaybackCancellationStopsWorkerWithoutAcknowledgingMarker() async throws {
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            holdActionPush: true
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service)
        guard case let .followed(feedID) = try await library.applyRemoteFollow(podcast) else {
            return XCTFail("Expected remote follow")
        }
        try await library.setPlayback(current: EpisodeID(feedID: feedID, guid: "one"), position: 15)
        let markersBeforePush = try await library.syncMarkers()
        let marker = try XCTUnwrap(markersBeforePush.first { $0.domain == .playback })
        let push = Task { await service.pushPlayback() }
        await transport.waitForActionPush()

        await service.cancelPlaybackSync()
        await push.value

        let markersAfterCancellation = try await library.syncMarkers()
        XCTAssertTrue(markersAfterCancellation.contains(marker))
        XCTAssertFalse(service.isSyncingPlayback)
    }
    @MainActor
    func testDeferredPlaybackMutationsUseOneCadenceTimerAndOnePush() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await library.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let sleepGate = ServiceSleepGate()
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: transport),
            sleep: { _ in await sleepGate.sleep() }
        )
        await connect(service, strategy: .merge)
        await transport.clearEvents()
        let episodeID = EpisodeID(feedID: feedID, guid: "one")

        try await library.setPlayback(current: episodeID, position: 1)
        await sleepGate.waitForStart()
        try await library.setPlayback(current: episodeID, position: 2)
        await sleepGate.release()
        await service.pushPlayback()

        let actions = await transport.pushedActions
        let events = await transport.events
        let timerCount = await sleepGate.count
        XCTAssertEqual(timerCount, 1)
        XCTAssertEqual(events.filter { $0 == .pushActions }.count, 1)
        XCTAssertEqual(actions.last?.position, 2)
    }

    @MainActor
    func testNextcloudStartupIncrementalDailyFullAndManualFull() async throws {
        let transport = RecordingTransport(capabilities: nextcloudCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service)
        await transport.clearEvents()

        await service.syncStartup()
        clock.value = clock.value.addingTimeInterval(86_401)
        await service.syncStartup()
        await service.syncNow()

        let queries = await transport.events.compactMap { event -> GPodderEpisodeActionQuery? in
            guard case let .pullActions(query) = event else { return nil }
            return query
        }
        XCTAssertEqual(queries, [.incremental(since: 0), .full, .full])
    }

    @MainActor
    func testForegroundSyncPullsOnlyTheStaleDomain() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service)
        clock.value = clock.value.addingTimeInterval(301)
        await service.pullPlayback(query: .incremental(since: 0))
        await transport.clearEvents()

        await service.syncForegroundIfStale()

        let events = await transport.events
        XCTAssertTrue(events.contains(.currentSubscriptions))
        XCTAssertFalse(events.contains { if case .pullActions = $0 { true } else { false } })

        clock.value = clock.value.addingTimeInterval(301)
        await service.pullSubscriptions(forceCurrent: true)
        await transport.clearEvents()
        await service.syncForegroundIfStale()

        let playbackOnlyEvents = await transport.events
        XCTAssertTrue(playbackOnlyEvents.contains(.pullActions(.incremental(since: 0))))
        XCTAssertFalse(playbackOnlyEvents.contains(.currentSubscriptions))
        XCTAssertFalse(playbackOnlyEvents.contains { if case .incrementalSubscriptions = $0 { true } else { false } })
    }

    @MainActor
    func testForegroundSyncPullsBeforePushingFreshMarkers() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.configureSyncAccount(serverURL: syncURL, username: "alice", deviceID: "phone")
        _ = try await library.follow(podcast)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)
        await transport.clearEvents()

        await service.syncForegroundIfStale()

        let events = await transport.events
        let currentPull = try XCTUnwrap(events.firstIndex { $0 == .currentSubscriptions })
        let deltaPull = try XCTUnwrap(events.firstIndex { $0 == .incrementalSubscriptions(0) })
        let push = try XCTUnwrap(events.firstIndex {
            if case .pushSubscriptions = $0 { true } else { false }
        })
        XCTAssertLessThan(currentPull, push)
        XCTAssertLessThan(deltaPull, push)
        guard case let .pushSubscriptions(add, remove) = events[push] else {
            return XCTFail("Expected subscription marker push")
        }
        XCTAssertEqual(add, [podcast.requestedURL.absoluteString])
        XCTAssertTrue(remove.isEmpty)
        let markersAfterSync = try await library.syncMarkers()
        XCTAssertTrue(markersAfterSync.isEmpty)
    }


    @MainActor
    func testNextcloudPodcastDetailUsesGlobalFiveMinutePullGuard() async throws {
        let transport = RecordingTransport(capabilities: nextcloudCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await library.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)
        await transport.clearEvents()

        await service.syncPodcast(feedID)
        var events = await transport.events
        XCTAssertFalse(events.contains { if case .pullActions = $0 { true } else { false } })

        clock.value = clock.value.addingTimeInterval(301)
        await service.syncPodcast(feedID)
        events = await transport.events
        XCTAssertTrue(events.contains(.pullActions(.full)))
        let actionCursorsAfterFullPull = try await library.podcastActionCursors()
        XCTAssertNotNil(actionCursorsAfterFullPull.first?.lastPulledAt)

        await transport.clearEvents()
        clock.value = clock.value.addingTimeInterval(301)
        await service.syncPodcast(feedID)
        events = await transport.events
        XCTAssertTrue(events.contains(.pullActions(.incremental(since: 0))))
        XCTAssertFalse(events.contains(.pullActions(.full)))

        await transport.clearEvents()
        clock.value = clock.value.addingTimeInterval(86_400)
        await service.syncStartup()
        events = await transport.events
        XCTAssertTrue(events.contains(.pullActions(.full)))
    }

    @MainActor
    func testStandardPodcastSyncUsesFilteredQueryWithoutAdvancingGlobalCursor() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await library.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)
        let syncAccountBeforePull = try await library.syncAccount()
        let globalCursor = syncAccountBeforePull?.actionCursor
        await transport.clearEvents()

        await service.syncPodcast(feedID)

        let events = await transport.events
        XCTAssertTrue(events.contains(.pullActions(
            .podcast(url: podcast.requestedURL.absoluteString, since: 0)
        )))
        let syncAccountAfterPull = try await library.syncAccount()
        let actionCursorsAfterPull = try await library.podcastActionCursors()
        XCTAssertEqual(syncAccountAfterPull?.actionCursor, globalCursor)
        XCTAssertNotNil(actionCursorsAfterPull.first?.lastPulledAt)
    }

    @MainActor
    func testRSSFailureDoesNotRollBackPersistedRemoteStub() async throws {
        let remoteURL = URL(string: "https://remote.example/feed.xml")!
        ServiceRSSURLProtocol.handler = { _ in
            (HTTPURLResponse(url: remoteURL, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }
        let transport = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [remoteURL.absoluteString], remove: [], timestamp: 1)
        )
        let library = try await LibraryStore.open(storeURL: storeURL)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))

        await connect(service)

        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(library.podcast(url: remoteURL)?.title, "remote.example")
        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertNotNil(reloaded.podcast(url: remoteURL))
    }

    @MainActor
    func testDisconnectClearsOnlyAccountScopedStateAndCredentials() async throws {
        let transport = RecordingTransport(capabilities: standardCapabilities)
        let library = try await LibraryStore.open(storeURL: storeURL)
        _ = try await library.applyRemoteFollow(podcast)
        let service = makeService(library: library, factory: .init(defaultTransport: transport))
        await connect(service, strategy: .merge)

        await service.disconnect()

        let credentials = try await stateStore.credentials()
        XCTAssertFalse(service.isConnected)
        let accountAfterDisconnect = try await library.syncAccount()
        let markersAfterDisconnect = try await library.syncMarkers()
        let cursorsAfterDisconnect = try await library.podcastActionCursors()
        XCTAssertNil(accountAfterDisconnect)
        XCTAssertTrue(markersAfterDisconnect.isEmpty)
        XCTAssertTrue(cursorsAfterDisconnect.isEmpty)
        XCTAssertNotNil(library.podcast(url: podcast.requestedURL))
        XCTAssertEqual(credentials, GPodderCredentials(password: nil, appToken: nil))
    }

    @MainActor
    func testQueuedRemoteCommitCannotReplaceAccountAfterDisconnect() async throws {
        let gate = ServiceDatabaseGate()
        let library = try await LibraryStore.open(storeURL: storeURL, saveHook: { try gate.intercept() })
        _ = try await library.applyRemoteFollow(podcast)
        let alice = RecordingTransport(capabilities: standardCapabilities)
        let bob = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [podcast.requestedURL.absoluteString], remove: [], timestamp: 3),
            fullActions: .init(actions: [], serverTimestamp: 7)
        )
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: alice, byUsername: ["bob": bob])
        )
        await connect(service, strategy: .merge)
        let storedOldAccount = try await library.syncAccount()
        let oldAccount = try XCTUnwrap(storedOldAccount)
        let feedID = try XCTUnwrap(library.podcast(url: podcast.requestedURL)?.feedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try await library.setPlayback(current: episodeID, position: 10)
        let oldMarkers = try await library.syncMarkers()
        XCTAssertTrue(oldMarkers.contains { $0.domain == .playback && $0.generation == oldAccount.generation })
        await alice.setFullActions(.init(actions: [
            GPodderEpisodeAction(
                podcast: podcast.requestedURL.absoluteString,
                episode: "https://example.com/one.mp3",
                guid: "one",
                action: "play",
                timestamp: 20,
                position: 40,
                total: 60
            )
        ], serverTimestamp: 41))

        gate.arm()
        let oldPull = Task { await service.pullPlayback(query: .full) }
        defer { gate.release() }
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)
        let disconnect = Task { await service.disconnect() }
        await Task.yield()
        gate.release()
        await oldPull.value
        await disconnect.value
        let disconnectedAccount = try await library.syncAccount()
        let disconnectedMarkers = try await library.syncMarkers()
        XCTAssertNil(disconnectedAccount)
        XCTAssertTrue(disconnectedMarkers.isEmpty)
        await service.connect(serverURL: syncURL, username: "bob", secret: "bob-secret", strategy: .useServer)

        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        let markers = try await library.syncMarkers()
        let credentials = try await stateStore.credentials()
        XCTAssertEqual(account.username, "bob")
        XCTAssertNotEqual(account.generation, oldAccount.generation)
        XCTAssertEqual(account.actionCursor, 7)
        XCTAssertEqual(account.subscriptionCursor, 3)
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 0)
        XCTAssertTrue(markers.allSatisfy { $0.generation == account.generation })
        XCTAssertEqual(credentials.password, "bob-secret")
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let reopenedAccount = try await reopened.syncAccount()
        XCTAssertEqual(reopenedAccount, account)
    }

    @MainActor
    func testGatedBaselineReplacementKeepsCredentialsPairedWithCommittedAccount() async throws {
        let gate = ServiceDatabaseGate()
        let library = try await LibraryStore.open(storeURL: storeURL, saveHook: { try gate.intercept() })
        let alice = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [], remove: [], timestamp: 11),
            fullActions: .init(actions: [], serverTimestamp: 12)
        )
        let bob = RecordingTransport(
            capabilities: standardCapabilities,
            current: .init(add: [], remove: [], timestamp: 21),
            fullActions: .init(actions: [], serverTimestamp: 22)
        )
        let service = makeService(
            library: library,
            factory: .init(defaultTransport: alice, byUsername: ["bob": bob])
        )

        gate.arm()
        let oldConnection = Task {
            await service.connect(serverURL: syncURL, username: "alice", secret: "alice-secret", strategy: .useServer)
        }
        defer { gate.release() }
        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered)
        let replacement = Task {
            await service.connect(serverURL: syncURL, username: "bob", secret: "bob-secret", strategy: .useServer)
        }
        await Task.yield()
        gate.release()
        await oldConnection.value
        await replacement.value

        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        let credentials = try await stateStore.credentials()
        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(service.configuration?.username, "bob")
        XCTAssertEqual(account.username, "bob")
        XCTAssertEqual(account.subscriptionCursor, 21)
        XCTAssertEqual(account.actionCursor, 22)
        XCTAssertEqual(credentials.password, "bob-secret")
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let reopenedAccount = try await reopened.syncAccount()
        XCTAssertEqual(reopenedAccount, account)
    }

    @MainActor
    private func connect(
        _ service: GPodderSyncService,
        strategy: GPodderConnectionStrategy = .useServer
    ) async {
        await service.connect(
            serverURL: syncURL,
            username: "alice",
            secret: "secret",
            strategy: strategy
        )
    }

    @MainActor
    private func makeService(
        library: LibraryStore,
        factory: TransportFactoryBox,
        sleep: @escaping GPodderSleep = { _ in }
    ) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            stateStore: stateStore,
            rssClient: RSSClient(session: makeRSSSession()),
            transportFactory: { configuration, secret in
                factory.make(configuration: configuration, secret: secret)
            },
            now: { [clock] in clock!.value },
            sleep: sleep
        )
    }

    private var stateStore: GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory)
    }

    private var storeURL: URL { directory.appendingPathComponent("library.store") }
    private var syncURL: URL { URL(string: "https://sync.example.com")! }
    private var standardCapabilities: GPodderServerCapabilities {
        .init(kind: .standard, supportsPodcastActionFilter: true, supportsAggregatedActions: true)
    }
    private var nextcloudCapabilities: GPodderServerCapabilities {
        .init(kind: .nextcloud, supportsPodcastActionFilter: false, supportsAggregatedActions: true)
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
                )
            ]
        )
    }

    private func makeRSSSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServiceRSSURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class ServiceClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: Date

    init(_ value: Date) {
        storedValue = value
    }

    var value: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedValue
        }
        set {
            lock.lock()
            storedValue = newValue
            lock.unlock()
        }
    }
}

private final class ServiceSaveControl: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false
    private var nextFailure = false

    var shouldFail: Bool {
        lock.lock()
        defer { lock.unlock() }
        if nextFailure {
            nextFailure = false
            return true
        }
        return failing
    }

    func setFailing(_ failing: Bool) {
        lock.lock()
        self.failing = failing
        lock.unlock()
    }

    func failNextSave() {
        lock.lock()
        nextFailure = true
        lock.unlock()
    }
}

private final class ServiceDatabaseGate: Sendable {
    private let state = Mutex((armed: false, blocked: false))
    private let entered = DispatchSemaphore(value: 0)
    private let released = DispatchSemaphore(value: 0)

    func arm() {
        state.withLock { $0.armed = true }
    }

    func intercept() throws {
        let shouldBlock = state.withLock { value in
            guard value.armed else { return false }
            value.armed = false
            value.blocked = true
            return true
        }
        guard shouldBlock else { return }
        entered.signal()
        defer { state.withLock { $0.blocked = false } }
        guard released.wait(timeout: .now() + .seconds(5)) == .success else {
            throw ServiceFailure.save
        }
    }

    func waitUntilEntered() -> Bool {
        entered.wait(timeout: .now() + .seconds(5)) == .success
    }

    func release() {
        released.signal()
    }
}

private actor ServiceSleepGate {
    private(set) var count = 0
    private var started: CheckedContinuation<Void, Never>?
    private var releaseSleep: CheckedContinuation<Void, Never>?

    func sleep() async {
        count += 1
        started?.resume()
        started = nil
        await withCheckedContinuation { releaseSleep = $0 }
    }

    func waitForStart() async {
        guard count == 0 else { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        releaseSleep?.resume()
        releaseSleep = nil
    }
}

private final class ServiceRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCount = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }

    func record() {
        lock.lock()
        storedCount += 1
        lock.unlock()
    }
}


private enum ServiceFailure: Error {
    case connection
    case save
    case secretWrite
}

private enum TransportEvent: Equatable {
    case testConnection
    case currentSubscriptions
    case incrementalSubscriptions(Int)
    case pushSubscriptions(add: [String], remove: [String])
    case pullActions(GPodderEpisodeActionQuery)
    case pushActions
}

private actor RecordingTransport: GPodderTransport {
    private(set) var events: [TransportEvent] = []
    private(set) var pushedActions: [GPodderEpisodeAction] = []
    private(set) var maxConcurrentActionPulls = 0
    private let capabilities: GPodderServerCapabilities
    private let current: GPodderSubscriptionPullResult
    private let subscriptionDelta: GPodderSubscriptionPullResult
    private var fullActions: GPodderEpisodeActionPullResult
    private let podcastActions: [GPodderEpisodeAction]
    private let connectionError: Error?
    private var holdFirstActionPull: Bool
    private var failSubscriptionPull = false
    private let holdActionPush: Bool
    private var activeActionPulls = 0
    private var actionPullCount = 0
    private var firstActionPullStarted = false
    private var firstActionPullWaiter: CheckedContinuation<Void, Never>?
    private var heldActionPull: CheckedContinuation<GPodderEpisodeActionPullResult, Never>?
    private var actionPushWaiter: CheckedContinuation<Void, Never>?

    init(
        capabilities: GPodderServerCapabilities,
        current: GPodderSubscriptionPullResult = .init(add: [], remove: [], timestamp: 0),
        subscriptionDelta: GPodderSubscriptionPullResult = .init(add: [], remove: [], timestamp: 0),
        fullActions: GPodderEpisodeActionPullResult = .init(actions: [], serverTimestamp: 0),
        podcastActions: [GPodderEpisodeAction] = [],
        holdFirstActionPull: Bool = false,
        holdActionPush: Bool = false,
        connectionError: Error? = nil
    ) {
        self.capabilities = capabilities
        self.current = current
        self.subscriptionDelta = subscriptionDelta
        self.fullActions = fullActions
        self.podcastActions = podcastActions
        self.holdFirstActionPull = holdFirstActionPull
        self.holdActionPush = holdActionPush
        self.connectionError = connectionError
    }

    func clearEvents() {
        events.removeAll()
        pushedActions.removeAll()
    }

    func setFullActions(_ actions: GPodderEpisodeActionPullResult) {
        fullActions = actions
    }

    func failNextSubscriptionPull() {
        failSubscriptionPull = true
    }

    func waitForFirstActionPull() async {
        guard !firstActionPullStarted else { return }
        await withCheckedContinuation { firstActionPullWaiter = $0 }
    }

    func waitForConcurrentActionPull() async -> Bool {
        for _ in 0..<100 {
            if actionPullCount > 1 { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return actionPullCount > 1
    }

    func releaseFirstActionPull() {
        heldActionPull?.resume(returning: fullActions)
        heldActionPull = nil
    }
    func waitForActionPush() async {
        if events.contains(.pushActions) { return }
        await withCheckedContinuation { actionPushWaiter = $0 }
    }

    func testConnection() async throws -> GPodderServerCapabilities {
        events.append(.testConnection)
        if let connectionError { throw connectionError }
        return capabilities
    }

    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult {
        events.append(.currentSubscriptions)
        return current
    }

    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        events.append(.incrementalSubscriptions(since))
        if failSubscriptionPull {
            failSubscriptionPull = false
            throw ServiceFailure.connection
        }
        return subscriptionDelta.timestamp == 0
            ? .init(add: subscriptionDelta.add, remove: subscriptionDelta.remove, timestamp: since)
            : subscriptionDelta
    }

    func pushSubscriptions(add: [String], remove: [String]) async throws -> GPodderSubscriptionPushResult {
        events.append(.pushSubscriptions(add: add, remove: remove))
        return .init(rewrites: [], serverTimestamp: nil)
    }

    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        events.append(.pullActions(query))
        actionPullCount += 1
        activeActionPulls += 1
        maxConcurrentActionPulls = max(maxConcurrentActionPulls, activeActionPulls)
        defer { activeActionPulls -= 1 }
        if holdFirstActionPull {
            holdFirstActionPull = false
            firstActionPullStarted = true
            firstActionPullWaiter?.resume()
            firstActionPullWaiter = nil
            return await withCheckedContinuation { heldActionPull = $0 }
        }
        if query == .full { return fullActions }
        if case .podcast = query {
            return .init(actions: podcastActions, serverTimestamp: 20)
        }
        let cursor: Int
        switch query {
        case .incremental(let since), .podcast(_, let since): cursor = since
        case .full: cursor = 0
        }
        return .init(actions: [], serverTimestamp: cursor)
    }

    func pushEpisodeActions(_ actions: [GPodderEpisodeAction]) async throws -> GPodderEpisodeActionPushResult {
        events.append(.pushActions)
        pushedActions.append(contentsOf: actions)
        if let actionPushWaiter {
            self.actionPushWaiter = nil
            actionPushWaiter.resume()
        }
        if holdActionPush {
            try await Task.sleep(for: .seconds(60))
        }
        return .init(rewrites: [], serverTimestamp: nil)
    }
}

private final class TransportFactoryBox: @unchecked Sendable {
    private let lock = NSLock()
    private let defaultTransport: RecordingTransport
    private let byUsername: [String: RecordingTransport]
    private(set) var creationCount = 0

    init(defaultTransport: RecordingTransport, byUsername: [String: RecordingTransport] = [:]) {
        self.defaultTransport = defaultTransport
        self.byUsername = byUsername
    }

    func make(configuration: GPodderConfiguration, secret: String) -> any GPodderTransport {
        lock.lock()
        creationCount += 1
        lock.unlock()
        return byUsername[configuration.username] ?? defaultTransport
    }
}

private final class ServiceSecrets: GPodderSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var failedSetValue: String?
    private var failedRemoveKey: String?

    func value(for key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }
    func failNextSet(of value: String) {
        lock.lock()
        failedSetValue = value
        lock.unlock()
    }
    func failNextRemove(of key: String) {
        lock.lock()
        failedRemoveKey = key
        lock.unlock()
    }

    func set(_ value: String, for key: String) throws {
        lock.lock()
        if failedSetValue == value {
            failedSetValue = nil
            lock.unlock()
            throw ServiceFailure.secretWrite
        }
        values[key] = value
        lock.unlock()
    }

    func removeValue(for key: String) throws {
        lock.lock()
        if failedRemoveKey == key {
            failedRemoveKey = nil
            lock.unlock()
            throw ServiceFailure.secretWrite
        }
        values.removeValue(forKey: key)
        lock.unlock()
    }
}

private final class ServiceRSSURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static let lock = NSLock()

    static func removeAll() {
        lock.lock()
        handler = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let handler = Self.handler
        Self.lock.unlock()
        do {
            let (response, data) = try handler?(request) ?? (
                HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                Data()
            )
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
