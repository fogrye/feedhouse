import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// What connecting, syncing and disconnecting a gPodder account does to the library and the listening state.
/// The transport is scripted, so each test pins what the service sends and keeps; GPodderClientTests pins the
/// HTTP requests behind each transport call.
final class GPodderAccountSyncTests: XCTestCase {
    private let atlasURL = URL(string: "https://example.com/atlas.xml")!
    private var directory: URL!
    private var suiteName: String!
    private var secrets: InMemorySecrets!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        suiteName = makeIsolatedDefaultsSuite()
        secrets = InMemorySecrets()
    }

    @MainActor
    func testRejectedCredentialsKeepTheSetupFormWithTheServerErrorAndStoreNothing() async throws {
        let library = try await openLibrary()
        let transport = ScriptedTransport(connectionError: .authentication)
        let service = makeService(library, transport)
        let model = GPodderSettingsViewModel()
        model.serverURL = "https://sync.example.com"
        model.username = "alice"
        model.secret = "wrong-password"

        model.connect(sync: service, library: library)
        await waitUntil { model.showingError }

        XCTAssertEqual(service.errorMessage, "Invalid username or password")
        XCTAssertFalse(service.isConfigured)
        XCTAssertNil(service.configuration)
        let account = try await library.syncAccount()
        XCTAssertNil(account)
        XCTAssertEqual(try secrets.keys(withPrefix: "account."), [])
        let events = await transport.events
        XCTAssertEqual(events, [.probe], "A rejected sign-in must not pull or push anything")
    }

    @MainActor
    func testDisconnectAfterRelaunchForgetsTheAccountSoTheNextLaunchNeverSyncs() async throws {
        let transport = ScriptedTransport()
        let first = makeService(try await openLibrary(), transport)
        await connect(first)
        XCTAssertTrue(first.isConfigured)

        let relaunchedLibrary = try await openLibrary()
        let relaunched = makeService(relaunchedLibrary, transport)
        await relaunched.restore()
        XCTAssertTrue(relaunched.isConfigured)
        XCTAssertEqual(relaunched.configuration?.username, "alice")
        await relaunched.disconnect()
        XCTAssertFalse(relaunched.isConfigured)
        XCTAssertNil(relaunched.errorMessage)
        XCTAssertEqual(try secrets.keys(withPrefix: "account."), [])

        await transport.clearEvents()
        let nextLaunch = makeService(try await openLibrary(), transport)
        await nextLaunch.restore()
        await nextLaunch.syncNow()
        XCTAssertFalse(nextLaunch.isConfigured)
        let account = try await relaunchedLibrary.syncAccount()
        XCTAssertNil(account)
        let events = await transport.events
        XCTAssertEqual(events, [], "A disconnected account must not sync")
        let uploaded = await transport.uploadedActions
        XCTAssertTrue(uploaded.isEmpty)
    }

    /// An account restored from saved settings has never detected its server; it asks for Full Repair and stays
    /// offline until then instead of probing the server at launch.
    @MainActor
    func testRestoredAccountWithoutServerKindAsksForRepairBeforeAnyTraffic() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set("https://sync.example.com", forKey: "gpodder.serverURL")
        defaults.set("alice", forKey: "gpodder.username")
        defaults.set("phone", forKey: "gpodder.deviceID")
        try secrets.set("secret", for: "password")
        let library = try await openLibrary()
        let transport = ScriptedTransport()
        let service = makeService(library, transport)
        let model = GPodderSettingsViewModel()

        await service.restore()
        await service.syncNow()
        await model.refreshStatuses(from: library)

        XCTAssertTrue(service.isConfigured)
        XCTAssertEqual(service.configuration?.username, "alice")
        XCTAssertEqual(service.errorMessage, "Run Full Repair to finish setup")
        XCTAssertEqual(model.healthError(sync: service), "Run Full Repair to finish setup")
        let offline = await transport.events
        XCTAssertEqual(offline, [], "Restoring a configured account must not probe the server")

        await service.repairNow()
        let repaired = await transport.events
        XCTAssertEqual(repaired.first, .probe)
        XCTAssertTrue(repaired.contains(.current))
        XCTAssertTrue(repaired.contains(.actions(.full)))
        XCTAssertTrue(service.isConfigured)
    }

    @MainActor
    func testFailedActionUploadKeepsCompletionReportsPendingWorkAndRetries() async throws {
        let library = try await openLibrary()
        let one = try await followAtlas(library).one
        let transport = ScriptedTransport()
        let service = makeService(library, transport)
        await connect(service)
        await transport.failNextActionPush(with: .server(500))

        try await library.setPlayed(one, isPlayed: true)
        await service.syncNow()

        XCTAssertTrue(try XCTUnwrap(library.episode(id: one)).isPlayed)
        let model = GPodderSettingsViewModel()
        await model.refreshStatuses(from: library)
        XCTAssertEqual(model.healthError(sync: service), "Server error (500)")
        XCTAssertNotNil(model.status(for: .playback)?.errorMessage)
        XCTAssertNotEqual(model.workSummary(for: model.status(for: .playback)), "Up to date")
        let attempts = await transport.uploadedActions
        XCTAssertEqual(attempts.count, 1)
        let reopened = try await openLibrary()
        XCTAssertTrue(try XCTUnwrap(reopened.episode(id: one)).isPlayed)

        await service.syncNow()
        await model.refreshStatuses(from: library)
        let retried = await transport.uploadedActions
        XCTAssertEqual(retried.count, 2)
        XCTAssertEqual(retried.last?.map(\.guid), ["one"])
        XCTAssertNil(model.healthError(sync: service))
        XCTAssertEqual(model.workSummary(for: model.status(for: .playback)), "Up to date")
        XCTAssertTrue(try XCTUnwrap(library.episode(id: one)).isPlayed)
    }

    @MainActor
    func testDeviceDeltaCannotRevealAnAccountWideFeedButFullRepairDoes() async throws {
        let library = try await openLibrary()
        _ = try await followAtlas(library)
        let transport = ScriptedTransport(accountSubscriptions: [atlasURL.absoluteString])
        let service = makeService(library, transport)
        await connect(service)
        let repairOnly = URL(string: "https://repair-only.example.com/feed.xml")!
        await transport.setAccountSubscriptions([atlasURL.absoluteString, repairOnly.absoluteString])
        await transport.clearEvents()

        await service.syncNow()
        let incremental = await transport.events
        XCTAssertFalse(incremental.contains(.current))
        XCTAssertTrue(incremental.contains { if case .subscriptions(let since) = $0 { since > 0 } else { false } })
        XCTAssertNil(library.podcast(url: repairOnly), "A device delta cannot reveal a change it did not return")
        XCTAssertNotNil(library.podcast(url: atlasURL))

        await service.repairNow()
        let repair = await transport.events
        XCTAssertTrue(repair.contains(.current))
        XCTAssertNotNil(library.podcast(url: repairOnly))
        XCTAssertNotNil(library.podcast(url: atlasURL))
    }

    @MainActor
    func testLocalCompletionSurvivesAnOlderRemotePartialPosition() async throws {
        let library = try await openLibrary()
        let one = try await followAtlas(library).one
        let transport = ScriptedTransport(accountSubscriptions: [atlasURL.absoluteString])
        let service = makeService(library, transport)
        await connect(service)
        try await library.setPlayed(one, isPlayed: true)
        await service.syncNow()

        let now = Int(Date().timeIntervalSince1970)
        await transport.setNewActions([remoteAction("one", position: 300, timestamp: now - 600, total: 1_979)])
        await transport.clearEvents()
        await service.syncNow()

        let events = await transport.events
        XCTAssertTrue(events.contains { if case .actions(.incremental) = $0 { true } else { false } })
        XCTAssertTrue(try XCTUnwrap(library.episode(id: one)).isPlayed)
    }

    @MainActor
    func testRemotePartialPositionResumesTheEpisodeFromThatPosition() async throws {
        let library = try await openLibrary()
        let two = try await followAtlas(library).two
        let now = Int(Date().timeIntervalSince1970) + 1
        let transport = ScriptedTransport(
            accountSubscriptions: [atlasURL.absoluteString],
            actionHistory: [remoteAction("two", position: 777, timestamp: now, total: 1_400)]
        )
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: library, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        await connect(makeService(library, transport, controller: controller))

        let episode = try XCTUnwrap(library.episode(id: two))
        XCTAssertEqual(episode.progress, 777)
        let detail = EpisodeDetailViewModel()
        XCTAssertEqual(detail.primaryLabel(for: episode, player: player), "Resume Episode")
        XCTAssertEqual(detail.primaryTime(for: episode, player: player), "11 min left")

        detail.primaryAction(for: episode, player: player)
        let identity = try XCTUnwrap(player.playback.identity)
        XCTAssertEqual(identity.episodeID, two)
        guard case let .replace(_, position, _, _) = try XCTUnwrap(engine.commands.last) else {
            return XCTFail("Expected the episode to load")
        }
        XCTAssertEqual(position, 777)
        engine.emitPrepared(duration: 1_400, identity: identity)
        XCTAssertEqual(player.clock.position, 777)
    }

    @MainActor
    func testPausedSeekUploadsItsPositionAsAPlayAction() async throws {
        let library = try await openLibrary()
        let one = try await followAtlas(library).one
        let transport = ScriptedTransport(accountSubscriptions: [atlasURL.absoluteString])
        let engine = ManualPlaybackEngine(automaticallyPrepare: false)
        let controller = PlaybackController(library: library, engine: engine)
        let service = makeService(library, transport, controller: controller)
        await connect(service)

        controller.playEpisode(one)
        let identity = try XCTUnwrap(controller.projection.playback.identity)
        engine.emitPrepared(duration: 1_979, identity: identity)
        controller.seek(to: 990)
        controller.pausePlayback()
        try await controller.flushPersistence()
        await service.syncNow()

        let uploaded = await transport.uploadedActions.flatMap { $0 }
        let action = try XCTUnwrap(uploaded.last { $0.guid == "one" })
        XCTAssertEqual(action.action, "play")
        XCTAssertEqual(action.position, 990)
        XCTAssertEqual(action.device, service.configuration?.deviceID)
        XCTAssertFalse(try XCTUnwrap(library.episode(id: one)).isPlayed)
    }

    /// A thousand remote listening actions over the stress fixture's feeds: the import lands, survives a reopen
    /// without contacting the server, and the next pull asks for everything since one second before the cursor.
    @MainActor
    func testLargeRemoteHistoryAppliesSurvivesReopenAndOverlapsTheCursor() async throws {
        let cursor = 1_900_000_000
        let library = try await openLibrary()
        let podcasts = await UITestFixtureCatalog.makeStressPodcasts()
        for podcast in podcasts.prefix(stressFeeds) {
            _ = try await library.follow(podcast)
        }
        let transport = ScriptedTransport(
            accountSubscriptions: podcasts.prefix(stressFeeds).map(\.requestedURL.absoluteString),
            actionHistory: stressActions(), actionCursor: cursor
        )
        await connect(makeService(library, transport))

        let finished = try XCTUnwrap(stressEpisode(in: library, feed: stressFeeds, episode: 500))
        XCTAssertTrue(finished.isPlayed)
        let partial = try XCTUnwrap(stressEpisode(in: library, feed: 1, episode: 1))
        XCTAssertFalse(partial.isPlayed)
        XCTAssertEqual(partial.progress, 900)

        await transport.clearEvents()
        let reopened = try await openLibrary()
        let relaunched = makeService(reopened, transport)
        await relaunched.restore()
        let offline = await transport.events
        XCTAssertEqual(offline, [], "Offline restoration must not probe the server")
        XCTAssertEqual(reopened.podcasts.count, stressFeeds)
        XCTAssertTrue(try XCTUnwrap(stressEpisode(in: reopened, feed: stressFeeds, episode: 500)).isPlayed)

        await relaunched.syncNow()
        let resumed = await transport.events
        XCTAssertTrue(resumed.contains(.actions(.incremental(since: cursor - 1))), "\(resumed)")
    }

    // MARK: - Helpers

    @MainActor
    private func connect(_ service: GPodderSyncService) async {
        await service.connect(serverURL: URL(string: "https://sync.example.com")!, username: "alice", secret: "secret")
    }

    @MainActor
    private func openLibrary() async throws -> LibraryStore {
        try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
    }

    @MainActor
    private func makeService(
        _ library: LibraryStore, _ transport: ScriptedTransport, controller: PlaybackController? = nil
    ) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            playbackController: controller ?? PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory),
            transportFactory: { _, _, _ in transport }
        )
    }

    @MainActor
    private func followAtlas(_ library: LibraryStore) async throws -> (one: EpisodeID, two: EpisodeID) {
        let feedID = try await library.followNew(Podcast(
            requestedURL: atlasURL, effectiveURL: atlasURL, title: "Atlas Signals", episodes: [
                Episode(guid: "one", title: "First Coordinates",
                        enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 1_979),
                Episode(guid: "two", title: "Second Bearings",
                        enclosureURL: URL(string: "https://example.com/two.mp3")!, duration: 1_400)
            ]
        ))
        return (EpisodeID(feedID: feedID, guid: "one"), EpisodeID(feedID: feedID, guid: "two"))
    }

    private func remoteAction(_ guid: String, position: Int, timestamp: Int, total: Int) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: atlasURL.absoluteString, episode: "https://example.com/\(guid).mp3", guid: guid,
            action: "play", timestamp: timestamp, position: position, started: 0, total: total,
            device: "remote-device"
        )
    }

    /// Two of the UI fixture's twenty 500-episode feeds. Importing remote history is quadratic today (500 actions
    /// take about 1 s, 1,000 about 5 s, 2,500 about 28 s), so the full 10,000-action history cannot fit a test.
    private let stressFeeds = 2

    private func stressActions() -> [GPodderEpisodeAction] {
        (1 ... stressFeeds).flatMap { feed in
            (1 ... 500).map { episode in
                let guid = String(format: "stress-%02d-%03d", feed, episode)
                let timestamp = 1_700_000_000 + (feed - 1) * 500 + episode
                return GPodderEpisodeAction(
                    podcast: String(format: "https://fixtures.feedhouse.example/stress-%02d.xml", feed),
                    episode: "https://fixtures.feedhouse.example/\(guid).mp3", guid: guid, action: "play",
                    timestamp: timestamp, position: feed == stressFeeds && episode == 500 ? 1_800 : 900,
                    started: timestamp, total: 1_800, device: "remote-stress-device"
                )
            }
        }
    }

    @MainActor
    private func stressEpisode(in library: LibraryStore, feed: Int, episode: Int) -> StoredEpisode? {
        let url = URL(string: String(format: "https://fixtures.feedhouse.example/stress-%02d.xml", feed))!
        guard let feedID = library.podcast(url: url)?.feedID else { return nil }
        return library.episode(id: EpisodeID(feedID: feedID, guid: String(format: "stress-%02d-%03d", feed, episode)))
    }
}

private enum Exchange: Equatable {
    case probe, current, subscriptions(since: Int), actions(GPodderEpisodeActionQuery)
    case pushSubscriptions, pushActions
}

/// A standard gPodder server whose answers each test scripts. Device deltas never carry account-wide changes;
/// only the current (account-wide) list does.
private actor ScriptedTransport: GPodderTransport {
    private(set) var events: [Exchange] = []
    /// Every action upload attempt, failed ones included, decoded.
    private(set) var uploadedActions: [[GPodderEpisodeAction]] = []
    private let connectionError: GPodderError?
    private var accountSubscriptions: [String]
    private let actionHistory: [GPodderEpisodeAction]
    private var newActions: [GPodderEpisodeAction] = []
    private let actionCursor: Int
    private var actionPushFailures: [GPodderError] = []
    private var subscriptionCursor = 10

    init(
        connectionError: GPodderError? = nil, accountSubscriptions: [String] = [],
        actionHistory: [GPodderEpisodeAction] = [], actionCursor: Int = 100
    ) {
        self.connectionError = connectionError
        self.accountSubscriptions = accountSubscriptions
        self.actionHistory = actionHistory
        self.actionCursor = actionCursor
    }

    func clearEvents() { events.removeAll() }
    func setAccountSubscriptions(_ urls: [String]) { accountSubscriptions = urls }
    func setNewActions(_ actions: [GPodderEpisodeAction]) { newActions = actions }
    func failNextActionPush(with error: GPodderError) { actionPushFailures.append(error) }

    func testConnection() async throws -> GPodderServerKind {
        events.append(.probe)
        if let connectionError { throw connectionError }
        return .standard
    }

    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult {
        events.append(.current)
        return .init(add: accountSubscriptions, remove: [], timestamp: subscriptionCursor)
    }

    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        events.append(.subscriptions(since: since))
        subscriptionCursor += 1
        return .init(add: [], remove: [], timestamp: subscriptionCursor)
    }

    func pushSubscriptions(body: Data) async throws -> GPodderSubscriptionPushResult {
        events.append(.pushSubscriptions)
        subscriptionCursor += 1
        return .init(rewrites: [], serverTimestamp: subscriptionCursor)
    }

    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        events.append(.actions(query))
        let actions = query == .full ? actionHistory : newActions
        return .init(actions: actions, serverTimestamp: actionCursor, responseServerTime: Date())
    }

    func logout() async {}
    func feedhouseInfo() async throws -> FeedHouseServerInfo? { nil }
    func feedhouseUpdates(since: Int) async throws -> FeedHouseUpdates { throw GPodderError.malformedResponse }
    func feedhouseSearch(source: String, query: String) async throws -> [DirectoryPodcast] { [] }
    func feedhousePriority(_ episodes: [ProxyPriorityEpisode]) async throws {}
    func feedhouseQueue(device: String) async throws -> ProxyQueue { throw GPodderError.http(404) }
    func feedhousePostQueue(_ post: ProxyQueuePost) async throws -> ProxyQueueAnswer { throw GPodderError.http(404) }
    func feedhouseMismatch(_ report: ProxyMismatchReport) async throws {}
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult {
        events.append(.pushActions)
        uploadedActions.append(try JSONDecoder().decode([GPodderEpisodeAction].self, from: body))
        if !actionPushFailures.isEmpty { throw actionPushFailures.removeFirst() }
        return .init(rewrites: [], serverTimestamp: actionCursor)
    }
}
