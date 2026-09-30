import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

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
        let sync = GPodderSyncService(
            libraryStore: library, playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine())
        )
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = try await LibraryStore.open(inMemory: true)
        let suite = "MaintenanceCoordinator.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let transport = MaintenanceTransport()
        let sync = GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: GPodderStateStore(defaultsSuiteName: suite, secrets: MaintenanceSecrets(),
                                          directory: directory),
            transportFactory: { _, _, _ in transport }
        )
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
        try await Task.sleep(for: .milliseconds(300))
        let freshPulls = await transport.subscriptionPulls
        XCTAssertEqual(freshPulls, connectedPulls, "A recent exchange must not be repeated on foreground entry")

        coordinator.scenePhaseChanged(.background)
        currentDate = Date().addingTimeInterval(AppMaintenanceCoordinator.foregroundSyncAge + 60)
        coordinator.scenePhaseChanged(.active)
        var stalePulls = freshPulls
        for _ in 0..<40 where stalePulls == freshPulls {
            try await Task.sleep(for: .milliseconds(50))
            stalePulls = await transport.subscriptionPulls
        }
        XCTAssertGreaterThan(stalePulls, freshPulls, "Opening the app after a while must pull remote changes")
    }

    @MainActor
    func testBackgroundRepairGrantRespectsPowerAndNetworkTransitions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = try await LibraryStore.open(inMemory: true)
        let suite = "MaintenanceCoordinator.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let transport = MaintenanceTransport()
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let sync = GPodderSyncService(
            libraryStore: library, playbackController: controller,
            stateStore: GPodderStateStore(defaultsSuiteName: suite, secrets: MaintenanceSecrets(),
                                          directory: directory),
            transportFactory: { _, _, _ in transport }
        )
        await sync.connect(serverURL: URL(string: "https://sync.example.com")!,
                           username: "alice", secret: "secret")
        let feeds = FeedRefreshService(libraryStore: library)
        let environment = MaintenanceEnvironment(monitorSystem: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        environment.updatePower(.battery, lowPowerMode: false)
        let future = Date().addingTimeInterval(25 * 3600)
        let coordinator = AppMaintenanceCoordinator(library: library, sync: sync, feeds: feeds,
                                                     environment: environment, now: { future })
        addTeardownBlock { await coordinator.stop() }
        coordinator.start()
        _ = await coordinator.runBackground(.repair, deadline: future.addingTimeInterval(10))
        let onBattery = await transport.fullActionPulls
        environment.updatePower(.charging, lowPowerMode: false)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: true)
        _ = await coordinator.runBackground(.repair, deadline: future.addingTimeInterval(10))
        let onExpensive = await transport.fullActionPulls
        XCTAssertEqual(onExpensive, onBattery)
        environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
        _ = await coordinator.runBackground(.repair, deadline: future.addingTimeInterval(10))
        let onCharging = await transport.fullActionPulls
        XCTAssertGreaterThan(onCharging, onBattery)
    }
    @MainActor
    func testCursorlessExchangeAdvancesCadenceWithoutRecordingImportSuccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let podcast = Podcast(requestedURL: feedURL, effectiveURL: feedURL, title: "Boundary", episodes: [
            Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 100),
        ])
        guard case let .followed(feedID) = try await library.follow(podcast) else {
            return XCTFail("Expected followed podcast")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let suite = "MaintenanceCoordinator.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let transport = MaintenanceTransport(cursorless: true)
        let sync = GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: GPodderStateStore(defaultsSuiteName: suite, secrets: MaintenanceSecrets(),
                                          directory: directory),
            transportFactory: { _, _, _ in transport }
        )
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

        let actionsBeforeBoundary = await transport.actionUploads
        try await library.setPlayed(episodeID, isPlayed: true)
        coordinator.playbackBoundary()
        currentDate = future.addingTimeInterval(11)
        _ = await coordinator.runBackground(.short, deadline: currentDate.addingTimeInterval(10))
        let actionsAfterBoundary = await transport.actionUploads
        XCTAssertEqual(actionsAfterBoundary, actionsBeforeBoundary + 1,
                       "A local played action must upload before the routine exchange cadence")
        let subscriptionsAfterBoundary = await transport.subscriptionPulls
        XCTAssertEqual(subscriptionsAfterBoundary, firstCount)
    }

    private enum Execution: CaseIterable { case foreground, audio, backgroundGrant }

    /// Every execution context exchanges incrementally on any power; full repair waits for external power.
    @MainActor
    func testSyncRunsInEveryExecutionContextAndRepairOnlyOnPower() async throws {
        for execution in Execution.allCases {
            for power in [MaintenanceEnvironmentSnapshot.Power.battery, .charging] {
                let label = "\(execution) on \(power)"
                let fixture = try await makeConnectedFixture()
                let pullsBefore = await fixture.transport.subscriptionPulls
                let repairsBefore = await fixture.transport.fullActionPulls
                fixture.environment.updatePower(power, lowPowerMode: false)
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
                var pulls = pullsBefore
                var repairs = repairsBefore
                for _ in 0..<40 where pulls == pullsBefore || (power == .charging && repairs == repairsBefore) {
                    try await Task.sleep(for: .milliseconds(50))
                    pulls = await fixture.transport.subscriptionPulls
                    repairs = await fixture.transport.fullActionPulls
                }
                XCTAssertGreaterThan(pulls, pullsBefore, "\(label): incremental exchange must run")
                if power == .charging {
                    XCTAssertGreaterThan(repairs, repairsBefore, "\(label): repair must run on external power")
                } else {
                    XCTAssertEqual(repairs, repairsBefore, "\(label): repair must not run on battery")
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
            let feeds = FeedRefreshService(libraryStore: library, fetch: { _, _, _ in
                await fetches.increment()
                return .notModified(FeedResponseMetadata(etag: "v1"))
            })
            let sync = GPodderSyncService(
                libraryStore: library, playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine())
            )
            let environment = MaintenanceEnvironment(monitorSystem: false)
            environment.updateNetwork(satisfied: true, constrained: false, expensive: false)
            let coordinator = AppMaintenanceCoordinator(library: library, sync: sync, feeds: feeds, environment: environment)
            let grant = UUID()
            coordinator.beginBackgroundGrant(grant, deadline: Date().addingTimeInterval(revoke ? 60 : -1))
            coordinator.start()
            coordinator.scenePhaseChanged(.active)
            if revoke {
                try await Task.sleep(for: .milliseconds(200))
                let held = await fetches.count
                XCTAssertEqual(held, 0, "A live grant owns the work")
                await coordinator.revokeBackgroundGrant(grant)
            }
            var count = 0
            for _ in 0..<40 where count == 0 {
                try await Task.sleep(for: .milliseconds(50))
                count = await fetches.count
            }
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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "MaintenanceCoordinator.\(UUID().uuidString)"
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let library = try await LibraryStore.open(inMemory: true)
        let transport = MaintenanceTransport()
        let sync = GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: GPodderStateStore(defaultsSuiteName: suite, secrets: MaintenanceSecrets(),
                                          directory: directory),
            transportFactory: { _, _, _ in transport }
        )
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
}

private actor FetchCounter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor MaintenanceTransport: GPodderTransport {
    private(set) var fullActionPulls = 0
    private(set) var subscriptionPulls = 0
    private(set) var actionUploads = 0
    private let cursorless: Bool
    init(cursorless: Bool = false) { self.cursorless = cursorless }
    func testConnection() async throws -> GPodderServerCapabilities { .init(kind: .standard) }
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
        if query == .full { fullActionPulls += 1 }
        return .init(actions: [], serverTimestamp: cursorless ? nil : 1)
    }
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult {
        actionUploads += 1
        return .init(rewrites: [], serverTimestamp: 1)
    }
}

private final class MaintenanceSecrets: GPodderSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func value(for key: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }
    func set(_ value: String, for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
    }
    func removeValue(for key: String) throws {
        lock.lock(); defer { lock.unlock() }
        values.removeValue(forKey: key)
    }
    func keys(withPrefix prefix: String) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        return values.keys.filter { $0.hasPrefix(prefix) }
    }
}
