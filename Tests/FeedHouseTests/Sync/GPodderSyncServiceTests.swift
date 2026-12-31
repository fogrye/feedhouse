import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class GPodderSyncServiceTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var secrets: InMemorySecrets!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        suiteName = makeIsolatedDefaultsSuite()
        secrets = InMemorySecrets()
    }

    /// What the baseline does to the library is pinned by LibraryStoreSyncTests; this is the service's part.
    @MainActor
    func testFirstConnectionRunsTheBaselineExchangeAndRestoresOfflineWithTheStoredServerKind() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 4),
            delta: .init(add: [], remove: [], timestamp: 7),
            fullActions: .init(actions: [], serverTimestamp: 9, responseServerTime: Date(timeIntervalSince1970: 10))
        )
        let factory = TransportFactoryBox(transport)
        let service = makeService(library, factory)

        await service.connect(serverURL: syncURL, username: "alice", secret: "secret")
        XCTAssertTrue(service.isConfigured)
        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        XCTAssertEqual(account.subscriptionCursor, 7)
        XCTAssertEqual(account.actionCursor, 9)
        let baselineEvents = await transport.events
        XCTAssertEqual(Array(baselineEvents.prefix(4)), [.probe, .current, .subscriptions(0), .actions(.full)])

        await transport.clearEvents()
        let restored = makeService(library, factory)
        await restored.restore()
        XCTAssertTrue(restored.isConfigured)
        XCTAssertEqual(restored.configuration?.username, "alice")
        let offlineEvents = await transport.events
        XCTAssertEqual(offlineEvents, [])
        XCTAssertEqual(factory.lastPersistedKind, .standard)
    }

    @MainActor
    func testFirstConnectionDoesNotEchoRemoteListeningBackToTheServer() async throws {
        let feedURL = URL(string: "https://example.com/echo.xml")!
        let feed = Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "echo",
            episodes: [Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!,
                               duration: 100)]
        )
        let library = try await openLibrary()
        let feedID = try await library.followNew(feed)
        let transport = RecordingTransport(
            current: .init(add: [feedURL.absoluteString], remove: [], timestamp: 4),
            delta: .init(add: [], remove: [], timestamp: 7),
            fullActions: .init(actions: [
                .init(podcast: feedURL.absoluteString, episode: "https://example.com/one.mp3",
                      guid: "one", action: "play", timestamp: 8, position: 100, total: 100)
            ], serverTimestamp: 9, responseServerTime: Date(timeIntervalSince1970: 10))
        )
        let service = makeService(library, TransportFactoryBox(transport))

        await service.connect(serverURL: syncURL, username: "alice", secret: "secret")

        XCTAssertTrue(library.episode(id: EpisodeID(feedID: feedID, guid: "one"))?.isPlayed == true)
        let events = await transport.events
        XCTAssertFalse(events.contains(.pushActions), "Remote completion must not be uploaded again: \(events)")
    }

    @MainActor
    func testIncrementalUsesOverlappingCursorsAndFullRepairReadsCompleteHistory() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 11),
            delta: .init(add: [], remove: [], timestamp: 12),
            fullActions: .init(actions: [], serverTimestamp: 21)
        )
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        await transport.clearEvents()

        await service.syncNow()
        let incremental = await transport.events
        XCTAssertEqual(incremental.count, 2)
        XCTAssertTrue(incremental.contains(.subscriptions(11)))
        XCTAssertTrue(incremental.contains(.actions(.incremental(since: 20))))
        XCTAssertFalse(incremental.contains(.current))
        await transport.clearEvents()

        await service.repairNow()
        let full = await transport.events
        XCTAssertTrue(full.contains(.current))
        XCTAssertTrue(full.contains(.actions(.full)))
        XCTAssertFalse(full.contains(.probe))
    }

    @MainActor
    func testSubscriptionFailureDoesNotPreventPlaybackPullOrClearItsError() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(current: .init(add: [], remove: [], timestamp: 4),
                                           fullActions: .init(actions: [], serverTimestamp: 5))
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        await transport.clearEvents()
        await transport.failNextSubscriptionPull()

        await service.syncNow()

        let events = await transport.events
        XCTAssertTrue(events.contains(.actions(.incremental(since: 4))))
        let statuses = try await library.syncDomainStatuses()
        let subscriptions = try XCTUnwrap(statuses.first { $0.domain == .subscriptions })
        let playback = try XCTUnwrap(statuses.first { $0.domain == .playback })
        XCTAssertNotNil(subscriptions.errorMessage)
        XCTAssertNil(playback.errorMessage)
        XCTAssertNotNil(playback.lastSuccessfulAt)
    }

    @MainActor
    func testPlainServerSeesOnlyOneInfoRequestPerSyncAndNothingElse() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 1), fullActions: .init(actions: [], serverTimestamp: 2)
        )
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        let afterConnect = await transport.infoCalls
        XCTAssertEqual(afterConnect, 1, "Connect's own check covers its first sync")
        await service.syncNow()
        await service.syncNow()
        let infoCalls = await transport.infoCalls
        let sinces = await transport.updateSinces
        let posts = await transport.priorityPosts
        XCTAssertEqual(infoCalls, 3)
        XCTAssertEqual(sinces, [])
        XCTAssertEqual(posts.count, 0)
        XCTAssertNil(service.feedHouseServer)
    }

    @MainActor
    func testProxySyncPullsUpdatesFromTheStoredCursorMinusOneAndKeepsInfoWhenItFails() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 1), fullActions: .init(actions: [], serverTimestamp: 2)
        )
        await transport.serveProxy(
            FeedHouseServerInfo(version: "abc", capabilities: ["updates", "future"]),
            updates: FeedHouseUpdates(timestamp: 50, episodes: [])
        )
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        XCTAssertEqual(service.feedHouseServer?.version, "abc")
        await service.syncNow()
        await transport.failInfo(true)
        await service.syncNow()
        let sinces = await transport.updateSinces
        XCTAssertEqual(sinces, [0, 49, 49])
        XCTAssertNotNil(service.feedHouseServer, "A failing info request keeps the last known server")
        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        let state = await stateStore.proxyState(for: account.generation)
        XCTAssertEqual(state.updatesCursor, 50)

        let restored = makeService(library, TransportFactoryBox(transport))
        await restored.restore()
        XCTAssertEqual(restored.feedHouseServer?.version, "abc")
        await restored.disconnect()
        XCTAssertNil(restored.feedHouseServer)
        let cleared = await stateStore.proxyState(for: account.generation)
        XCTAssertNil(cleared.info)
        XCTAssertNil(cleared.updatesCursor)
    }

    @MainActor
    func testSearchSourcesNeedTheCapabilityAndAConnectedAccount() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 1), fullActions: .init(actions: [], serverTimestamp: 2)
        )
        let source = ProxySearchSource(id: "videos", name: "Videos")
        await transport.serveProxy(FeedHouseServerInfo(version: "1", capabilities: [], sources: [source]))
        let service = makeService(library, TransportFactoryBox(transport))
        XCTAssertEqual(service.searchSources, [])
        await connect(service)
        XCTAssertEqual(service.searchSources, [], "The server can't search them")

        await transport.serveProxy(FeedHouseServerInfo(version: "2", capabilities: ["search"], sources: [source]))
        await service.syncNow()
        XCTAssertEqual(service.searchSources, [source])
        _ = try await service.search(source: source.id, query: "atlas")
        let searches = await transport.searches
        XCTAssertEqual(searches, ["videos"])

        await service.disconnect()
        XCTAssertEqual(service.searchSources, [])
    }

    func testStoredServerInfoWithoutSourcesStillDecodes() throws {
        let stored = Data(#"{"version":"abc","capabilities":["updates"]}"#.utf8)
        let info = try JSONDecoder().decode(FeedHouseServerInfo.self, from: stored)
        XCTAssertEqual(info, FeedHouseServerInfo(version: "abc", capabilities: ["updates"]))
    }

    /// The cursor is stored, so one that can't be used crashed every launch.
    @MainActor
    func testAnImpossibleUpdatesTimestampStartsOver() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 1), fullActions: .init(actions: [], serverTimestamp: 2)
        )
        await transport.serveProxy(
            FeedHouseServerInfo(version: "abc", capabilities: ["updates"]),
            updates: FeedHouseUpdates(timestamp: .min, episodes: [])
        )
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        // One stored by an earlier version.
        let account = try await library.syncAccount()
        var state = await stateStore.proxyState(for: try XCTUnwrap(account).generation)
        state.updatesCursor = .min
        await stateStore.saveProxyState(state)
        await service.syncNow()
        let sinces = await transport.updateSinces
        XCTAssertEqual(sinces, [0, 0])
    }

    @MainActor
    func testPriorityPostsTheFirstTenInOrderAndOnlyWhenTheListChanges() async throws {
        let url = URL(string: "https://example.com/big.xml")!
        let episodes = (0..<12).map {
            Episode(guid: "g\($0)", title: "E\($0)", enclosureURL: URL(string: "https://example.com/\($0).mp3")!,
                    duration: 60)
        }
        let library = try await openLibrary()
        let feedID = try await library.followNew(
            Podcast(requestedURL: url, effectiveURL: url, title: "big", episodes: episodes)
        )
        let ids = episodes.map { EpisodeID(feedID: feedID, guid: $0.guid) }
        try await library.setQueue(ids)
        let transport = RecordingTransport(
            current: .init(add: [url.absoluteString], remove: [], timestamp: 1),
            fullActions: .init(actions: [], serverTimestamp: 2)
        )
        await transport.serveProxy(FeedHouseServerInfo(version: "v", capabilities: ["priority"]))
        let service = makeService(library, TransportFactoryBox(transport), debounce: .milliseconds(20))
        await connect(service)

        var posts = await transport.priorityPosts
        XCTAssertEqual(posts.count, 1)
        XCTAssertEqual(posts[0].map(\.guid), (0..<10).map { "g\($0)" })
        XCTAssertEqual(posts[0][0].feed, url.absoluteString)
        XCTAssertEqual(posts[0][0].enclosure, "https://example.com/0.mp3")

        await service.syncNow()
        posts = await transport.priorityPosts
        XCTAssertEqual(posts.count, 1, "An unchanged list is not posted again")

        try await library.setQueue(Array(ids.reversed()))
        for _ in 0..<100 {
            if await transport.priorityPosts.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        posts = await transport.priorityPosts
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[1].first?.guid, "g11")

        try await library.setQueue([])
        await service.syncNow()
        posts = await transport.priorityPosts
        XCTAssertEqual(posts.last?.count, 0)
    }

    @MainActor
    func testAServerThatSyncsUpNextGetsSnapshotsInsteadOfPriorityPosts() async throws {
        let url = URL(string: "https://example.com/show.xml")!
        let library = try await openLibrary()
        let feedID = try await library.followNew(Podcast(
            requestedURL: url, effectiveURL: url, title: "show",
            episodes: [Episode(guid: "g1", title: "One", enclosureURL: URL(string: "https://example.com/1.mp3")!,
                               duration: 60)]
        ))
        let episode = EpisodeID(feedID: feedID, guid: "g1")
        try await library.setQueue([episode])
        let transport = RecordingTransport(
            current: .init(add: [url.absoluteString], remove: [], timestamp: 1),
            fullActions: .init(actions: [], serverTimestamp: 2)
        )
        await transport.serveProxy(FeedHouseServerInfo(version: "v", capabilities: ["priority", "queue"]))
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)

        let priority = await transport.priorityPosts
        let queue = await transport.queuePosts
        XCTAssertTrue(priority.isEmpty)
        XCTAssertEqual(queue.map { $0.episodes.map(\.guid) }, [["g1"]])
        XCTAssertEqual(queue.first?.device, service.configuration?.deviceID)

        await service.disconnect()
        XCTAssertNil(service.queueSync.isOwner)
    }

    @MainActor
    private func mismatchFixture(proxy: FeedHouseServerInfo?) async throws -> (
        service: GPodderSyncService, transport: RecordingTransport, episode: EpisodeID, feed: URL
    ) {
        let url = URL(string: "https://example.com/show.xml")!
        let library = try await openLibrary()
        let feedID = try await library.followNew(Podcast(
            requestedURL: url, effectiveURL: url, title: "show",
            episodes: [Episode(guid: "g1", title: "One", enclosureURL: URL(string: "https://example.com/1.mp3")!,
                               duration: 60)]
        ))
        let transport = RecordingTransport(
            current: .init(add: [url.absoluteString], remove: [], timestamp: 1),
            fullActions: .init(actions: [], serverTimestamp: 2)
        )
        await transport.serveProxy(proxy)
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        return (service, transport, EpisodeID(feedID: feedID, guid: "g1"), url)
    }

    @MainActor
    private func mismatchPosts(_ transport: RecordingTransport, count: Int) async throws -> [ProxyMismatchReport] {
        for _ in 0..<100 {
            if await transport.mismatchPosts.count >= count { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        // Long enough for a post that shouldn't happen to show up.
        try await Task.sleep(for: .milliseconds(60))
        return await transport.mismatchPosts
    }

    @MainActor
    func testATimelineMismatchIsReportedOncePerEpisodeAndObservedSize() async throws {
        let (service, transport, episode, feed) = try await mismatchFixture(
            proxy: FeedHouseServerInfo(version: "v", capabilities: ["updates", "mismatch"])
        )
        let stream = TimelineMismatch(
            episodeID: episode, size: 7, source: .stream, url: URL(string: "https://cdn.example/1.mp3")
        )

        service.reportTimelineMismatch(stream)
        service.reportTimelineMismatch(stream)
        var posts = try await mismatchPosts(transport, count: 1)
        XCTAssertEqual(posts, [ProxyMismatchReport(
            feed: feed.absoluteString, guid: "g1", enclosure: "https://example.com/1.mp3", size: 7,
            source: .stream, url: "https://cdn.example/1.mp3"
        )])

        // The same size again, even from another play, is not sent; another size is.
        service.reportTimelineMismatch(TimelineMismatch(episodeID: episode, size: 7, source: .download, url: nil))
        service.reportTimelineMismatch(TimelineMismatch(episodeID: episode, size: 8, source: .download, url: nil))
        posts = try await mismatchPosts(transport, count: 2)
        XCTAssertEqual(posts.map(\.size), [7, 8])
        XCTAssertEqual(posts.last?.source, .download)
        XCTAssertNil(posts.last?.url)

        // An address with a token, possibly another account's, stays here.
        service.reportTimelineMismatch(TimelineMismatch(
            episodeID: episode, size: 9, source: .stream, url: URL(string: "https://old.example/u/t0ken/audio/YQ.m4a")
        ))
        posts = try await mismatchPosts(transport, count: 3)
        XCTAssertEqual(posts.last?.size, 9)
        XCTAssertNil(posts.last?.url)
    }

    @MainActor
    func testATimelineMismatchThatCouldNotBeSentIsSentWithTheNextReport() async throws {
        let (service, transport, episode, _) = try await mismatchFixture(
            proxy: FeedHouseServerInfo(version: "v", capabilities: [])
        )
        await transport.failNextMismatches(1)
        let mismatch = TimelineMismatch(episodeID: episode, size: 9, source: .stream, url: nil)

        service.reportTimelineMismatch(mismatch)
        _ = try await mismatchPosts(transport, count: 1)
        service.reportTimelineMismatch(mismatch)
        let posts = try await mismatchPosts(transport, count: 2)

        XCTAssertEqual(posts.map(\.size), [9, 9], "no mismatch capability is listed: any FeedHouse proxy is sent to")
    }

    @MainActor
    func testATimelineMismatchIsNotReportedToAServerThatIsNotAProxy() async throws {
        let (service, transport, episode, _) = try await mismatchFixture(proxy: nil)

        service.reportTimelineMismatch(TimelineMismatch(episodeID: episode, size: 7, source: .stream, url: nil))

        let posts = try await mismatchPosts(transport, count: 1)
        XCTAssertTrue(posts.isEmpty)
    }

    @MainActor
    func testFailedDispatchedBatchIsDurableAndReconciledBeforeRetry() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(current: .init(add: [], remove: [], timestamp: 3),
                                           fullActions: .init(actions: [], serverTimestamp: 4))
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        let feed = podcast("outbox")
        _ = try await library.follow(feed)
        await transport.failNextSubscriptionPush()

        await service.syncNow()
        let batches = try await library.syncBatches(expectedGeneration: account.generation)
        XCTAssertTrue(batches.contains { $0.domain == .subscriptions && $0.state == .uncertain })
        XCTAssertNotNil(library.podcast(url: feed.requestedURL))
        let firstBodies = await transport.subscriptionBodies
        XCTAssertEqual(firstBodies.count, 1)

        await service.syncNow()
        let laterBodies = await transport.subscriptionBodies
        XCTAssertTrue(laterBodies.count >= 2)
        XCTAssertEqual(laterBodies.first, firstBodies.first)
        XCTAssertNotNil(library.podcast(url: feed.requestedURL))
    }

    @MainActor
    func testShortOpportunityIncludesBothDomainsWhenOneFails() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(current: .init(add: [], remove: [], timestamp: 5),
                                           fullActions: .init(actions: [], serverTimestamp: 6))
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        let storedAccount = try await library.syncAccount()
        let generation = try XCTUnwrap(storedAccount).generation
        await transport.clearEvents()
        await transport.failNextSubscriptionPull()

        let outcome = await service.exchange(request: .init(
            generation: generation, kind: .incremental, dueDomains: [.subscriptions, .playback],
            deadline: Date().addingTimeInterval(5), requestTimeout: 2
        ))
        XCTAssertTrue(outcome.completedDomains.contains(.playback))
        XCTAssertFalse(outcome.completedDomains.contains(.subscriptions))
        let events = await transport.events
        XCTAssertEqual(events.filter { if case .actions = $0 { return true }; return false }.count, 1)
    }

    @MainActor
    func testFailedCredentialStagingDoesNotReplaceCommittedAccountOrCredential() async throws {
        let library = try await openLibrary()
        let alice = RecordingTransport(current: .init(add: [], remove: [], timestamp: 8),
                                       fullActions: .init(actions: [], serverTimestamp: 9))
        let bob = RecordingTransport(current: .init(add: [], remove: [], timestamp: 20),
                                     fullActions: .init(actions: [], serverTimestamp: 21))
        let factory = TransportFactoryBox(alice, byUsername: ["bob": bob])
        let service = makeService(library, factory)
        await connect(service)
        let storedOld = try await library.syncAccount()
        let old = try XCTUnwrap(storedOld)
        let oldSecret = try await stateStore.credential(for: old)
        XCTAssertEqual(oldSecret, "secret")
        secrets.failNextSet(containing: "new-secret")

        await service.connect(serverURL: syncURL, username: "bob", secret: "new-secret")
        let candidateEvents = await bob.events
        XCTAssertEqual(candidateEvents, [.probe, .current, .subscriptions(0), .actions(.full)])

        let storedPersisted = try await library.syncAccount()
        let persisted = try XCTUnwrap(storedPersisted)
        XCTAssertEqual(persisted.generation, old.generation)
        XCTAssertEqual(persisted.username, "alice")
        let persistedSecret = try await stateStore.credential(for: persisted)
        XCTAssertEqual(persistedSecret, "secret")
        let credentialKeys = try secrets.keys(withPrefix: "account.")
        let oldCredentialKey = try XCTUnwrap(old.credentialKey)
        XCTAssertEqual(credentialKeys, [oldCredentialKey])
        XCTAssertTrue(service.isConfigured)
        XCTAssertEqual(service.configuration?.username, "alice")
    }

    @MainActor
    func testRequestTimeoutPersistsBackoffAndManualRetryOverridesIt() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 4),
            fullActions: .init(actions: [], serverTimestamp: 5)
        )
        let service = makeService(library, TransportFactoryBox(transport))
        await connect(service)
        let storedAccount = try await library.syncAccount()
        let generation = try XCTUnwrap(storedAccount).generation
        await transport.clearEvents()
        await transport.delayNextSubscriptionPull()
        let request = SyncExchangeRequest(
            generation: generation, kind: .incremental, dueDomains: [.subscriptions],
            deadline: Date().addingTimeInterval(5), requestTimeout: 0.01
        )
        _ = await service.exchange(request: request)
        let statuses = try await library.syncDomainStatuses()
        let subscription = try XCTUnwrap(statuses.first { $0.domain == .subscriptions })
        XCTAssertEqual(subscription.failureCount, 1)
        XCTAssertGreaterThan(try XCTUnwrap(subscription.retryAt), Date())
        await transport.clearEvents()
        _ = await service.exchange(request: request)
        let skipped = await transport.events
        XCTAssertTrue(skipped.isEmpty)
        await service.syncNow()
        let retried = await transport.events
        XCTAssertTrue(retried.contains(.subscriptions(3)))
        let afterRetry = try await library.syncDomainStatuses()
        XCTAssertNil(afterRetry.first { $0.domain == .subscriptions }?.errorCode)
    }

    @MainActor
    func testRestoreRetriesInterruptedLegacyCleanupWithoutRemovingScopedCredential() async throws {
        let library = try await openLibrary()
        let transport = RecordingTransport(
            current: .init(add: [], remove: [], timestamp: 1),
            fullActions: .init(actions: [], serverTimestamp: 1)
        )
        let factory = TransportFactoryBox(transport)
        let service = makeService(library, factory)
        await connect(service)
        let accountSnapshot = try await library.syncAccount()
        let account = try XCTUnwrap(accountSnapshot)
        try secrets.set("legacy", for: "password")
        try secrets.set("legacy-token", for: "appToken")
        secrets.failNextRemove(forKey: "appToken")
        await makeService(library, factory).restore()
        XCTAssertEqual(try secrets.value(for: "appToken"), "legacy-token")
        let restored = makeService(library, factory)
        await restored.restore()
        XCTAssertTrue(restored.isConfigured)
        XCTAssertNil(try secrets.value(for: "password"))
        XCTAssertNil(try secrets.value(for: "appToken"))
        let scopedSecret = try await stateStore.credential(for: account)
        XCTAssertEqual(scopedSecret, "secret")
    }

    @MainActor
    private func connect(_ service: GPodderSyncService) async {
        await service.connect(serverURL: syncURL, username: "alice", secret: "secret")
    }

    @MainActor
    private func openLibrary() async throws -> LibraryStore {
        try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
    }

    @MainActor
    private func makeService(
        _ library: LibraryStore, _ factory: TransportFactoryBox, debounce: Duration = .seconds(30)
    ) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: stateStore,
            transportFactory: { config, secret, capabilities in
                factory.make(configuration: config, secret: secret, persisted: capabilities)
            },
            priorityDebounce: debounce
        )
    }

    private var stateStore: GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory)
    }
    private var syncURL: URL { URL(string: "https://sync.example.com")! }
    private func podcast(_ name: String) -> Podcast {
        let url = URL(string: "https://example.com/\(name).xml")!
        return Podcast(requestedURL: url, effectiveURL: url, title: name, episodes: [])
    }
}

private enum ServiceFailure: Error { case request }

private enum TransportEvent: Equatable {
    case probe, current, subscriptions(Int), actions(GPodderEpisodeActionQuery)
    case pushSubscriptions, pushActions, logout
}

private actor RecordingTransport: GPodderTransport {
    private(set) var events: [TransportEvent] = []
    private(set) var subscriptionBodies: [Data] = []
    private let capabilities: GPodderServerKind
    private let current: GPodderSubscriptionPullResult
    private let delta: GPodderSubscriptionPullResult?
    private let fullActions: GPodderEpisodeActionPullResult
    private var subscriptionPullFails = false
    private var subscriptionPushFails = false
    private var delaySubscriptionPull = false

    init(current: GPodderSubscriptionPullResult,
         delta: GPodderSubscriptionPullResult? = nil,
         fullActions: GPodderEpisodeActionPullResult,
         kind: GPodderServerKind = .standard) {
        self.current = current
        self.delta = delta
        self.fullActions = fullActions
        capabilities = kind
    }

    func clearEvents() { events.removeAll() }
    func delayNextSubscriptionPull() { delaySubscriptionPull = true }
    func failNextSubscriptionPull() { subscriptionPullFails = true }
    func failNextSubscriptionPush() { subscriptionPushFails = true }

    func testConnection() async throws -> GPodderServerKind {
        events.append(.probe)
        return capabilities
    }
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult {
        events.append(.current)
        return current
    }
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        events.append(.subscriptions(since))
        if subscriptionPullFails { subscriptionPullFails = false; throw ServiceFailure.request }
        if delaySubscriptionPull {
            // Outlasts the request timeout under test; the service must cancel it long before this ends.
            delaySubscriptionPull = false
            try await Task.sleep(for: .seconds(2))
        }
        return delta ?? .init(add: [], remove: [], timestamp: max(since, current.timestamp))
    }
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        events.append(.actions(query))
        if query == .full { return fullActions }
        return .init(actions: [], serverTimestamp: fullActions.serverTimestamp)
    }
    func pushSubscriptions(body: Data) async throws -> GPodderSubscriptionPushResult {
        events.append(.pushSubscriptions)
        subscriptionBodies.append(body)
        if subscriptionPushFails { subscriptionPushFails = false; throw ServiceFailure.request }
        return .init(rewrites: [], serverTimestamp: 30)
    }
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult {
        events.append(.pushActions)
        return .init(rewrites: [], serverTimestamp: 30)
    }
    func logout() async { events.append(.logout) }

    // MARK: FeedHouse proxy (kept out of `events`, which other tests compare exactly)
    private(set) var infoCalls = 0
    private(set) var updateSinces: [Int] = []
    private(set) var priorityPosts: [[ProxyPriorityEpisode]] = []
    private(set) var mismatchPosts: [ProxyMismatchReport] = []
    private var mismatchFailures = 0
    func failNextMismatches(_ count: Int) { mismatchFailures = count }
    private var info: FeedHouseServerInfo?
    private var infoFails = false
    private var updates = FeedHouseUpdates(timestamp: 0, episodes: [])
    func serveProxy(_ info: FeedHouseServerInfo?, updates: FeedHouseUpdates? = nil) {
        self.info = info
        if let updates { self.updates = updates }
    }
    func failInfo(_ fails: Bool) { infoFails = fails }

    func feedhouseInfo() async throws -> FeedHouseServerInfo? {
        infoCalls += 1
        if infoFails { throw ServiceFailure.request }
        return info
    }
    func feedhouseUpdates(since: Int) async throws -> FeedHouseUpdates {
        updateSinces.append(since)
        return updates
    }
    private(set) var searches: [String] = []
    func feedhouseSearch(source: String, query: String) async throws -> [DirectoryPodcast] {
        searches.append(source)
        return []
    }
    func feedhousePriority(_ episodes: [ProxyPriorityEpisode]) async throws { priorityPosts.append(episodes) }
    private(set) var queuePosts: [ProxyQueuePost] = []
    func feedhouseQueue(device: String) async throws -> ProxyQueue { ProxyQueue(epoch: "a", owner: true, ops: []) }
    func feedhousePostQueue(_ post: ProxyQueuePost) async throws -> ProxyQueueAnswer {
        queuePosts.append(post)
        return ProxyQueueAnswer(epoch: "a", ops: [])
    }
    func feedhouseMismatch(_ report: ProxyMismatchReport) async throws {
        mismatchPosts.append(report)
        if mismatchFailures > 0 {
            mismatchFailures -= 1
            throw ServiceFailure.request
        }
    }
}

private final class TransportFactoryBox: @unchecked Sendable {
    private let lock = NSLock()
    private let fallback: RecordingTransport
    private let byUsername: [String: RecordingTransport]
    private var storedPersistedKind: GPodderServerKind?
    var lastPersistedKind: GPodderServerKind? {
        lock.lock(); defer { lock.unlock() }
        return storedPersistedKind
    }
    init(_ fallback: RecordingTransport, byUsername: [String: RecordingTransport] = [:]) {
        self.fallback = fallback
        self.byUsername = byUsername
    }
    func make(configuration: GPodderConfiguration, secret: String,
              persisted: GPodderServerKind?) -> any GPodderTransport {
        lock.lock()
        storedPersistedKind = persisted
        lock.unlock()
        return byUsername[configuration.username] ?? fallback
    }
}
