import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class AppMaintenanceCoordinatorTests: XCTestCase {
    func testBatteryAndUnknownPowerNeverAuthorizeRoutineRepair() {
        var environment = MaintenanceEnvironmentSnapshot(
            execution: .foreground, power: .unknown, lowPowerMode: false,
            networkSatisfied: true, networkConstrained: false, networkExpensive: false
        )
        XCTAssertTrue(environment.mayExchange)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.power = .battery
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.power = .charging
        XCTAssertTrue(environment.mayRepairAutomatically)
    }

    func testPowerNetworkAndExecutionTransitionsSuspendRepairWithoutBlockingShortExchange() {
        var environment = MaintenanceEnvironmentSnapshot(
            execution: .foreground, power: .full, lowPowerMode: false,
            networkSatisfied: true, networkConstrained: false, networkExpensive: false
        )
        environment.networkExpensive = true
        XCTAssertTrue(environment.mayExchange)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.networkExpensive = false
        environment.networkConstrained = true
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.networkConstrained = false
        environment.lowPowerMode = true
        XCTAssertEqual(environment.exchangeInterval, 30 * 60)
        XCTAssertFalse(environment.mayRepairAutomatically)
        environment.lowPowerMode = false
        XCTAssertEqual(environment.exchangeInterval, 15 * 60)
        environment.execution = .suspended
        XCTAssertFalse(environment.mayExchange)
        environment.execution = .audio
        XCTAssertTrue(environment.mayRepairAutomatically)
        environment.networkSatisfied = false
        XCTAssertFalse(environment.mayExchange)
    }
    @MainActor
    func testInactiveScenePhaseKeepsForegroundExecution() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sync = try makeSyncService(library: library)
        let environment = MaintenanceEnvironment(monitorSystem: false)
        let coordinator = AppMaintenanceCoordinator(
            library: library, sync: sync, feeds: FeedRefreshService(libraryStore: library), environment: environment
        )
        coordinator.scenePhaseChanged(.active)
        XCTAssertEqual(environment.snapshot.execution, .foreground)
        coordinator.scenePhaseChanged(.inactive)
        XCTAssertEqual(environment.snapshot.execution, .foreground,
                       "Control Center or the app switcher must not cancel in-flight sync")
        coordinator.scenePhaseChanged(.background)
        XCTAssertEqual(environment.snapshot.execution, .suspended)
    }

    @MainActor
    func testForegroundEntryPullsOnlyWhenLastExchangeIsStale() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let transport = MaintenanceTransport()
        let sync = try makeSyncService(library: library, transport: transport)
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!,
                           username: "alice", secret: "secret")
        let connectedPulls = await transport.subscriptionPulls
        var currentDate = Date().addingTimeInterval(30)
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updatePower(.battery, lowPowerMode: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        let coordinator = AppMaintenanceCoordinator(
            library: library, sync: sync, feeds: FeedRefreshService(libraryStore: library),
            environment: environment, now: { currentDate }
        )
        addTeardownBlock { await coordinator.stop() }
        coordinator.start()

        coordinator.scenePhaseChanged(.active)
        await coordinator.waitUntilIdle()
        let freshPulls = await transport.subscriptionPulls
        XCTAssertEqual(freshPulls, connectedPulls, "A recent exchange must not be repeated on foreground entry")

        coordinator.scenePhaseChanged(.background)
        currentDate = Date().addingTimeInterval(AppMaintenanceCoordinator.foregroundSyncAge + 60)
        coordinator.scenePhaseChanged(.active)
        await coordinator.waitUntilIdle()
        let stalePulls = await transport.subscriptionPulls
        XCTAssertEqual(stalePulls, freshPulls + 1, "Opening the app after a while must pull remote changes once")
    }

    /// Listening is pulled again after 30 s, on its own; a pause that lasts sends it, one that doesn't sends nothing.
    @MainActor
    func testListeningAloneIsExchangedOnAReturnAndAfterAPauseThatLasts() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let transport = MaintenanceTransport()
        let sync = try makeSyncService(library: library, transport: transport)
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!, username: "alice", secret: "secret")
        let subscriptions = await transport.subscriptionPulls
        var actions = await transport.actionPulls
        var currentDate = Date().addingTimeInterval(AppMaintenanceCoordinator.foregroundListeningAge + 15)
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updatePower(.battery, lowPowerMode: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        let coordinator = AppMaintenanceCoordinator(
            library: library, sync: sync, feeds: FeedRefreshService(libraryStore: library),
            environment: environment, now: { currentDate },
            sleep: { try await Task.sleep(for: min($0, .milliseconds(50))) }
        )
        addTeardownBlock { await coordinator.stop() }
        coordinator.start()
        func pulls() async throws -> Int {
            try await Task.sleep(for: .milliseconds(200))
            await coordinator.waitUntilIdle()
            let all = await transport.actionPulls
            defer { actions = all }
            return all - actions
        }

        coordinator.scenePhaseChanged(.active)
        var count = try await pulls()
        XCTAssertEqual(count, 1)

        currentDate += 5
        coordinator.listeningPaused()
        coordinator.listeningResumed()
        count = try await pulls()
        XCTAssertEqual(count, 0)

        // A subscription change waits for its schedule; the pause doesn't take it along.
        coordinator.request(.subscriptions)
        coordinator.listeningPaused()
        count = try await pulls()
        XCTAssertEqual(count, 1)
        let after = await transport.subscriptionPulls
        XCTAssertEqual(after, subscriptions)
    }

    /// Behind the lock screen a pause holds the system's time while it waits, then sends the position and nothing
    /// else; one that is resumed in time (a navigation prompt) sends nothing. Leaving the app sends everything.
    @MainActor
    func testAPauseInTheBackgroundSendsListeningAloneAndOnlyIfItLasts() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/feed.xml")!
        let transport = MaintenanceTransport()
        let sync = try makeSyncService(library: library, transport: transport)
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!, username: "alice", secret: "secret")
        _ = try await library.follow(Podcast(requestedURL: url, effectiveURL: url, title: "Example", episodes: []))
        let fetches = FetchCounter()
        let now = Date().addingTimeInterval(60)
        let feeds = FeedRefreshService(libraryStore: library, now: { now }, fetch: { _, _, _ in
            await fetches.increment()
            return .notModified(FeedResponseMetadata(etag: "v1"))
        })
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        let coordinator = AppMaintenanceCoordinator(
            library: library, sync: sync, feeds: feeds, environment: environment, now: { now },
            sleep: { try await Task.sleep(for: min($0, .milliseconds(100))) }
        )
        addTeardownBlock { await coordinator.stop() }
        coordinator.start()
        var (taken, released) = (0, 0)
        coordinator.takeBackgroundTime = { _ in
            taken += 1
            return { released += 1 }
        }
        let pulls = await transport.actionPulls
        let info = await transport.infoRequests
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(300))
            await coordinator.waitUntilIdle()
        }

        for _ in 0..<3 {
            coordinator.listeningPaused()
            coordinator.listeningResumed()
        }
        try await settle()
        var pulled = await transport.actionPulls
        XCTAssertEqual(pulled, pulls)
        XCTAssertEqual(taken, 3)
        XCTAssertEqual(released, 3)
        XCTAssertEqual(environment.snapshot.execution, .suspended, "No grant is left")

        coordinator.listeningPaused()
        XCTAssertEqual(environment.snapshot.execution, .background)
        try await settle()
        pulled = await transport.actionPulls
        XCTAssertEqual(pulled, pulls + 1)
        XCTAssertEqual(released, 4)
        XCTAssertEqual(environment.snapshot.execution, .suspended)
        var asked = await transport.infoRequests
        XCTAssertEqual(asked, info)
        var fetched = await fetches.count
        XCTAssertEqual(fetched, 0)

        // The system takes its time back while the pause waits.
        var expire: (@MainActor () -> Void)?
        coordinator.takeBackgroundTime = { expired in
            expire = expired
            return { released += 1 }
        }
        coordinator.listeningPaused()
        expire?()
        try await settle()
        pulled = await transport.actionPulls
        XCTAssertEqual(pulled, pulls + 1)
        XCTAssertEqual(released, 5)
        XCTAssertEqual(environment.snapshot.execution, .suspended)

        coordinator.flushBackgroundBoundary()
        _ = await coordinator.runBackground(.short, deadline: now.addingTimeInterval(20))
        asked = await transport.infoRequests
        XCTAssertEqual(asked, info + 1)
        fetched = await fetches.count
        XCTAssertEqual(fetched, 1)
    }

    @MainActor
    func testCursorlessExchangeAdvancesCadenceWithoutRecordingImportSuccess() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let podcast = Podcast(requestedURL: feedURL, effectiveURL: feedURL, title: "Boundary", episodes: [
            Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 100),
        ])
        let feedID = try await library.followNew(podcast)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let transport = MaintenanceTransport(cursorless: true)
        let sync = try makeSyncService(library: library, transport: transport)
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!,
                           username: "alice", secret: "secret")
        let future = Date().addingTimeInterval(25 * 3600)
        var currentDate = future
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updatePower(.battery, lowPowerMode: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        let feeds = FeedRefreshService(libraryStore: library, now: { future }, fetch: { _, _, _ in
            .notModified(FeedResponseMetadata())
        })
        let coordinator = AppMaintenanceCoordinator(library: library, sync: sync,
            feeds: feeds, environment: environment, now: { currentDate })
        addTeardownBlock { await coordinator.stop() }
        coordinator.start()
        _ = await coordinator.runBackground(.short, deadline: future.addingTimeInterval(10))
        let firstCount = await transport.subscriptionPulls
        XCTAssertGreaterThan(firstCount, 0)
        let statuses = try await library.syncDomainStatuses()
        let playback = try XCTUnwrap(statuses.first { $0.domain == .playback })
        XCTAssertNil(playback.lastSuccessfulAt)
        _ = await coordinator.runBackground(.short, deadline: future.addingTimeInterval(10))
        let secondCount = await transport.subscriptionPulls
        XCTAssertEqual(secondCount, firstCount)

        let actionsBeforeChange = await transport.actionUploads
        try await library.setPlayed(episodeID, isPlayed: true)
        currentDate = future.addingTimeInterval(11)
        _ = await coordinator.runBackground(.short, deadline: currentDate.addingTimeInterval(10))
        let actionsBeforeCadence = await transport.actionUploads
        XCTAssertEqual(actionsBeforeCadence, actionsBeforeChange,
                       "A local played action must wait in the outbox for the routine exchange cadence")
        currentDate = future.addingTimeInterval(environment.snapshot.exchangeInterval + 1)
        _ = await coordinator.runBackground(.short, deadline: currentDate.addingTimeInterval(10))
        let actionsAtCadence = await transport.actionUploads
        XCTAssertEqual(actionsAtCadence, actionsBeforeChange + 1, "The queued played action must upload at the cadence")
    }

    private enum Execution: CaseIterable { case foreground, audio, backgroundGrant }

    /// Every execution context exchanges incrementally on any power and network; full repair waits for external
    /// power and an inexpensive network.
    @MainActor
    func testSyncRunsInEveryExecutionContextAndRepairOnlyOnPowerAndInexpensiveNetwork() async throws {
        let conditions: [(power: MaintenanceEnvironmentSnapshot.Power, expensive: Bool, repairs: Bool)] = [
            (.battery, false, false), (.charging, false, true), (.charging, true, false)
        ]
        for execution in Execution.allCases {
            for condition in conditions {
                let label = "\(execution) on \(condition.power)\(condition.expensive ? ", expensive network" : "")"
                let fixture = try await makeConnectedFixture()
                let pullsBefore = await fixture.transport.subscriptionPulls
                let repairsBefore = await fixture.transport.fullActionPulls
                fixture.environment.updatePower(condition.power, lowPowerMode: false)
                fixture.environment.updateNetwork(satisfied: true, constrained: false, expensive: condition.expensive)
                fixture.coordinator.start()
                switch execution {
                case .foreground:
                    fixture.coordinator.sceneChanged(active: true)
                case .audio:
                    fixture.coordinator.audioChanged(active: true)
                case .backgroundGrant:
                    let deadline = fixture.future.addingTimeInterval(10)
                    _ = await fixture.coordinator.runBackground(.short, deadline: deadline)
                    _ = await fixture.coordinator.runBackground(.repair, deadline: deadline)
                }
                await fixture.coordinator.waitUntilIdle()
                let pulls = await fixture.transport.subscriptionPulls
                let repairs = await fixture.transport.fullActionPulls
                XCTAssertGreaterThan(pulls, pullsBefore, "\(label): incremental exchange must run")
                if condition.repairs {
                    XCTAssertGreaterThan(repairs, repairsBefore, "\(label): repair must run")
                } else {
                    XCTAssertEqual(repairs, repairsBefore, "\(label): repair must not run")
                }
                await fixture.coordinator.stop()
            }
        }
    }

    /// A BG launch consumes its OS request even when due dates do not move; settling must republish them.
    @MainActor
    func testSettleScheduleRepublishesUnchangedDates() async throws {
        let fixture = try await makeConnectedFixture()
        var published: [Date?] = []
        fixture.coordinator.onScheduleChanged = { refresh, _ in published.append(refresh) }
        fixture.coordinator.start()
        await fixture.coordinator.settleSchedule()
        await fixture.coordinator.settleSchedule()
        XCTAssertGreaterThanOrEqual(published.count, 2)
        XCTAssertNotNil(published.last ?? nil)
        XCTAssertEqual(published.suffix(2).first ?? nil, published.last ?? nil)
        await fixture.coordinator.stop()
    }

    /// A grant that is revoked, or abandoned past its deadline, must not keep due feeds from refreshing.
    @MainActor
    func testReleasedOrExpiredBackgroundGrantDoesNotStallForegroundFeedRefresh() async throws {
        for revoke in [true, false] {
            let library = try await LibraryStore.open(inMemory: true)
            let url = URL(string: "https://example.com/feed.xml")!
            let feed = Podcast(requestedURL: url, effectiveURL: url, title: "Example", episodes: [])
            _ = try await library.follow(feed)
            let fetches = FetchCounter()
            // One fixed clock, so the feed is due exactly now rather than a moment after the scheduler looks.
            let now = Date()
            let feeds = FeedRefreshService(libraryStore: library, now: { now }, fetch: { _, _, _ in
                await fetches.increment()
                return .notModified(FeedResponseMetadata(etag: "v1"))
            })
            let sync = try makeSyncService(library: library)
            let environment = MaintenanceEnvironment(monitorSystem: false)
            environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
            let coordinator = AppMaintenanceCoordinator(
                library: library, sync: sync, feeds: feeds, environment: environment, now: { now }
            )
            let grant = UUID()
            coordinator.beginBackgroundGrant(grant, deadline: now.addingTimeInterval(revoke ? 60 : -1))
            coordinator.start()
            coordinator.scenePhaseChanged(.active)
            if revoke {
                await coordinator.waitUntilIdle()
                let held = await fetches.count
                XCTAssertEqual(held, 0, "A live grant owns the work")
                await coordinator.revokeBackgroundGrant(grant)
            }
            await coordinator.waitUntilIdle()
            let count = await fetches.count
            XCTAssertGreaterThan(count, 0, revoke ? "Revoking a grant must resume scheduling"
                                                   : "An expired grant must not block scheduling")
            await coordinator.stop()
        }
    }

    private struct ConnectedFixture {
        let coordinator: AppMaintenanceCoordinator
        let environment: MaintenanceEnvironment
        let transport: MaintenanceTransport
        let future: Date
    }

    @MainActor
    private func makeConnectedFixture() async throws -> ConnectedFixture {
        let library = try await LibraryStore.open(inMemory: true)
        let transport = MaintenanceTransport()
        let sync = try makeSyncService(library: library, transport: transport)
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!,
                           username: "alice", secret: "secret")
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        // Past both the 15-minute exchange cadence and the 24-hour repair cadence.
        let future = Date().addingTimeInterval(25 * 3600)
        let coordinator = AppMaintenanceCoordinator(
            library: library, sync: sync, feeds: FeedRefreshService(libraryStore: library),
            environment: environment, now: { future }
        )
        return ConnectedFixture(coordinator: coordinator, environment: environment,
                                transport: transport, future: future)
    }

    /// A sync service with its own state store; without a transport it can't reach any server.
    @MainActor
    private func makeSyncService(library: LibraryStore, transport: MaintenanceTransport? = nil) throws -> GPodderSyncService {
        let transport = transport ?? MaintenanceTransport()
        return GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: try makeIsolatedSyncStateStore(),
            transportFactory: { _, _, _ in transport }
        )
    }
}

private actor FetchCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor MaintenanceTransport: GPodderTransport {
    private(set) var fullActionPulls = 0
    private(set) var subscriptionPulls = 0
    private(set) var actionUploads = 0
    private(set) var actionPulls = 0
    private let cursorless: Bool
    init(cursorless: Bool = false) { self.cursorless = cursorless }
    func testConnection() async throws -> GPodderServerKind { .standard }
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult {
        .init(add: [], remove: [], timestamp: 1)
    }
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        subscriptionPulls += 1
        return .init(add: [], remove: [], timestamp: max(1, since))
    }
    func pushSubscriptions(body: Data) async throws -> GPodderSubscriptionPushResult {
        .init(rewrites: [], serverTimestamp: 1)
    }
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        actionPulls += 1
        if query == .full { fullActionPulls += 1 }
        return .init(actions: [], serverTimestamp: cursorless ? nil : 1)
    }
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult {
        actionUploads += 1
        return .init(rewrites: [], serverTimestamp: 1)
    }
    func logout() async {}
    private(set) var infoRequests = 0
    func feedhouseInfo() async throws -> FeedHouseServerInfo? {
        infoRequests += 1
        return nil
    }
    func feedhouseUpdates(since: Int) async throws -> FeedHouseUpdates { throw GPodderError.malformedResponse }
    func feedhouseSearch(source: String, query: String) async throws -> [DirectoryPodcast] { [] }
    func feedhousePriority(_ episodes: [ProxyPriorityEpisode]) async throws {}
    func feedhouseQueue(device: String) async throws -> ProxyQueue { throw GPodderError.http(404) }
    func feedhousePostQueue(_ post: ProxyQueuePost) async throws -> ProxyQueueAnswer { throw GPodderError.http(404) }
    func feedhouseMismatch(_ report: ProxyMismatchReport) async throws {}
}
