import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class GPodderSyncServiceTests: XCTestCase {
    private var directory: URL!
    private var suiteName: String!
    private var secrets: ServiceSecrets!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "GPodderSyncServiceTests.\(UUID().uuidString)"
        secrets = ServiceSecrets()
    }

    override func tearDownWithError() throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    func testFirstConnectionMergesLocalMembershipWithRemoteBaselineAndSurvivesOfflineRestore() async throws {
        let localURL = URL(string: "https://example.com/local.xml")!
        let local = Podcast(
            requestedURL: localURL, effectiveURL: localURL, title: "local",
            episodes: [Episode(guid: "one", title: "One",
                               enclosureURL: URL(string: "https://example.com/one.mp3")!)]
        )
        let removed = podcast("removed")
        let remote = podcast("remote")
        let library = try await openLibrary()
        guard case .followed(let localID) = try await library.follow(local) else {
            return XCTFail("Expected local feed")
        }
        let localEpisodeID = EpisodeID(feedID: localID, guid: "one")
        try await library.setPlayed(localEpisodeID, isPlayed: true)
        guard case .followed(let removedID) = try await library.follow(removed) else {
            return XCTFail("Expected followed feed")
        }
        try await library.unfollow(feedID: removedID)
        let transport = RecordingTransport(
            current: .init(add: [removed.requestedURL.absoluteString, remote.requestedURL.absoluteString],
                           remove: [], timestamp: 4),
            delta: .init(add: [], remove: [], timestamp: 7),
            fullActions: .init(actions: [
                .init(podcast: localURL.absoluteString, episode: "https://example.com/one.mp3",
                      guid: "one", action: "play", timestamp: 8, position: 10, total: 100)
            ], serverTimestamp: 9, responseServerTime: Date(timeIntervalSince1970: 10))
        )
        let factory = TransportFactoryBox(transport)
        let service = makeService(library, factory)

        await service.connect(serverURL: syncURL, username: "alice", secret: "secret")
        XCTAssertTrue(service.isConfigured)
        XCTAssertNotNil(library.podcast(url: local.requestedURL))
        XCTAssertNotNil(library.podcast(url: remote.requestedURL))
        XCTAssertNil(library.podcast(feedID: removedID))
        XCTAssertTrue(library.episode(id: localEpisodeID)?.isPlayed == true)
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
        guard case .followed(let feedID) = try await library.follow(feed) else {
            return XCTFail("Expected followed feed")
        }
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
        secrets.failNextRemove(for: "appToken")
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
    private func makeService(_ library: LibraryStore, _ factory: TransportFactoryBox) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: stateStore,
            transportFactory: { config, secret, capabilities in
                factory.make(configuration: config, secret: secret, persisted: capabilities)
            }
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
    case pushSubscriptions, pushActions
}

private actor RecordingTransport: GPodderTransport {
    private(set) var events: [TransportEvent] = []
    private(set) var subscriptionBodies: [Data] = []
    private let capabilities: GPodderServerCapabilities
    private let current: GPodderSubscriptionPullResult
    private let delta: GPodderSubscriptionPullResult?
    private let fullActions: GPodderEpisodeActionPullResult
    private var subscriptionPullFails = false
    private var actionPullFails = false
    private var subscriptionPushFails = false
    private var delaySubscriptionPull = false

    init(current: GPodderSubscriptionPullResult,
         delta: GPodderSubscriptionPullResult? = nil,
         fullActions: GPodderEpisodeActionPullResult,
         kind: GPodderServerKind = .standard) {
        self.current = current
        self.delta = delta
        self.fullActions = fullActions
        capabilities = .init(kind: kind)
    }

    func clearEvents() { events.removeAll() }
    func delayNextSubscriptionPull() { delaySubscriptionPull = true }
    func failNextSubscriptionPull() { subscriptionPullFails = true }
    func failNextActionPull() { actionPullFails = true }
    func failNextSubscriptionPush() { subscriptionPushFails = true }

    func testConnection() async throws -> GPodderServerCapabilities {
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
            delaySubscriptionPull = false
            try await Task.sleep(for: .seconds(30))
        }
        return delta ?? .init(add: [], remove: [], timestamp: max(since, current.timestamp))
    }
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        events.append(.actions(query))
        if actionPullFails { actionPullFails = false; throw ServiceFailure.request }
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
              persisted: GPodderServerCapabilities?) -> any GPodderTransport {
        lock.lock()
        storedPersistedKind = persisted?.kind
        lock.unlock()
        return byUsername[configuration.username] ?? fallback
    }
}

private final class ServiceSecrets: GPodderSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var failedSetContaining: String?
    private var failedRemoveKey: String?
    func failNextRemove(for key: String) {
        lock.lock(); defer { lock.unlock() }
        failedRemoveKey = key
    }
    func failNextSet(containing text: String) {
        lock.lock(); defer { lock.unlock() }
        failedSetContaining = text
    }
    func value(for key: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }
    func set(_ value: String, for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        if let failedSetContaining, value.contains(failedSetContaining) {
            self.failedSetContaining = nil
            throw ServiceFailure.request
        }
        values[key] = value
    }
    func removeValue(for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        if failedRemoveKey == key {
            failedRemoveKey = nil
            throw ServiceFailure.request
        }
        values.removeValue(forKey: key)
    }
    func keys(withPrefix prefix: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return values.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }
}
