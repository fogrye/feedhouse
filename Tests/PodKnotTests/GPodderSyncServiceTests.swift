import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
final class GPodderSyncServiceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var secrets: SyncTestSecrets!

    override func setUpWithError() throws {
        suiteName = "GPodderSyncServiceTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        secrets = SyncTestSecrets()
        SyncRSSURLProtocol.configure(data: Self.feedData)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        SyncRSSURLProtocol.reset()
        secrets = nil
        directory = nil
        defaults = nil
        suiteName = nil
    }

    @MainActor
    func testConnectTestsCredentialsBeforeSavingAndRunsInitialSync() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        await service.connect(serverURL: serverURL, username: " alice \n", secret: "secret\n")

        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(service.configuration?.username, "alice")
        let savedConfiguration = await stateStore.configuration()
        let events = await transport.events()
        let credentials = try await stateStore.credentials()
        XCTAssertEqual(savedConfiguration?.username, "alice")
        XCTAssertEqual(credentials.password, "secret")
        XCTAssertEqual(events, [.testConnection, .pullSubscriptions(0), .pullActions(0)])
    }

    @MainActor
    func testConnectImportsSubscriptionsAndMultipleRemotePlaybackStates() async throws {
        let transport = SyncTestTransport()
        await transport.setSubscriptions(.init(add: [remoteFeedURL.absoluteString], remove: [], timestamp: 4))
        await transport.setActions(
            .init(
                actions: [
                    episodeAction(timestamp: 1, position: 23),
                    episodeAction(
                        timestamp: 2,
                        episode: "https://cdn.test/episode-two.mp3",
                        guid: "episode-two",
                        position: 45
                    )
                ],
                serverTimestamp: 2
            )
        )
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        await service.connect(serverURL: serverURL, username: "alice", secret: "secret")

        let feedID = try XCTUnwrap(library.snapshot.podcasts.first?.feedID)
        let syncState = try await stateStore.loadState()
        XCTAssertTrue(service.isConnected)
        XCTAssertNotNil(service.lastSuccessfulSync)
        XCTAssertNil(service.errorMessage)
        XCTAssertEqual(syncState.subscriptionCursor, 4)
        XCTAssertEqual(syncState.actionCursor, 2)
        XCTAssertEqual(library.episode(id: EpisodeID(feedID: feedID, guid: "episode"))?.progress, 23)
        XCTAssertEqual(library.episode(id: EpisodeID(feedID: feedID, guid: "episode-two"))?.progress, 45)
    }

    @MainActor
    func testFailedConnectionDoesNotPersistConfigurationOrCredentials() async throws {
        let transport = SyncTestTransport()
        await transport.failConnectionTests()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        await service.connect(serverURL: serverURL, username: "alice", secret: "secret")

        let configuration = await stateStore.configuration()
        let credentials = try await stateStore.credentials()
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(service.configuration)
        XCTAssertNil(configuration)
        XCTAssertNil(credentials.password)
        XCTAssertNil(credentials.appToken)
    }

    @MainActor
    func testStaleTestConnectionFailureCannotReplaceNewerConnectionState() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextConnectionTest()
        await transport.failNextConnectionTest()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        let test = Task { await service.testConnection(serverURL: serverURL, username: "alice", secret: "secret") }
        await transport.waitForConnectionTest()
        XCTAssertTrue(service.isConnecting)

        await service.connect(serverURL: serverURL, username: "alice", secret: "secret")
        XCTAssertTrue(service.isConnected)
        XCTAssertFalse(service.isConnecting)
        XCTAssertNil(service.errorMessage)

        await transport.releaseConnectionTest()
        await test.value
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    func testRestoreFailureInvalidatesVisibleConnectionState() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        _ = try await stateStore.saveConfiguration(
            serverURL: serverURL,
            username: "alice",
            password: "secret",
            appToken: nil
        )
        try Data("not state".utf8).write(to: directory.appendingPathComponent("state.json"))
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        await service.restore()

        XCTAssertNil(service.configuration)
        XCTAssertNil(service.lastSuccessfulSync)
        XCTAssertFalse(service.isConnected)
        XCTAssertNotNil(service.errorMessage)
    }

    @MainActor
    func testDuplicateConnectionsLeaveOneConfigurationAndCredentialPair() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextConnectionTest()
        let replacementURL = URL(string: "https://replacement.test")!
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        let first = Task {
            await service.connect(serverURL: serverURL, username: "alice", secret: "first-secret")
        }
        await transport.waitForConnectionTest()
        let second = Task {
            await service.connect(serverURL: replacementURL, username: "bob", secret: "second-secret")
        }
        await second.value
        await transport.releaseConnectionTest()
        await first.value

        let configuration = await stateStore.configuration()
        let credentials = try await stateStore.credentials()
        let events = await transport.events()
        XCTAssertEqual(service.configuration?.username, "alice")
        XCTAssertEqual(configuration?.username, "alice")
        XCTAssertEqual(configuration?.serverURL, serverURL)
        XCTAssertEqual(credentials.password, "first-secret")
        XCTAssertEqual(events.filter { $0 == .testConnection }.count, 1)
    }

    @MainActor
    func testDisconnectInvalidatesHeldConnection() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextConnectionTest()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)

        let connect = Task {
            await service.connect(serverURL: serverURL, username: "alice", secret: "secret")
        }
        await transport.waitForConnectionTest()
        let disconnect = Task { await service.disconnect() }
        await transport.waitForConnectionTestCancellation()
        await disconnect.value
        await transport.releaseConnectionTest()
        await connect.value

        let configuration = await stateStore.configuration()
        let credentials = try await stateStore.credentials()
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(service.configuration)
        XCTAssertNil(configuration)
        XCTAssertNil(credentials.password)
    }

    @MainActor
    func testStagedLocalSubscriptionDuringHeldFeedFetchShadowsRemoteRemoval() async throws {
        let transport = SyncTestTransport()
        await transport.setSubscriptions(
            .init(add: ["https://rss.test/other.xml"], remove: [remoteFeedURL.absoluteString], timestamp: 1)
        )
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        SyncRSSURLProtocol.holdNextResponse()

        let sync = Task { await service.syncNow() }
        await SyncRSSURLProtocol.waitForHeldResponse()
        try library.unfollow(feedID: feedID)
        _ = try library.follow(podcast)
        SyncRSSURLProtocol.releaseHeldResponse()
        await sync.value

        XCTAssertTrue(library.snapshot.podcasts.contains { $0.feedID == feedID })
    }

    @MainActor
    func testPullsBeforePushingCapturedSubscriptionAndActionOutboxes() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let action = episodeAction(timestamp: 1, position: 10)
        _ = try await stateStore.enqueueSubscriptionIntent(podcast: serverURL.absoluteString, operation: .follow)
        _ = try await stateStore.enqueueEpisodeAction(action)

        await service.syncNow()

        let events = await transport.events()
        XCTAssertEqual(
            events,
            [
                .pullSubscriptions(0),
                .pushSubscriptions(add: [serverURL.absoluteString], remove: []),
                .pullActions(0),
                .pushActions([action])
            ]
        )
        let state = try await stateStore.loadState()
        XCTAssertTrue(state.pendingSubscriptionIntents.isEmpty)
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
    }

    @MainActor
    func testPreStagedEpisodeActionUploadsAfterServiceRecreation() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        _ = try await stateStore.saveConfiguration(
            serverURL: serverURL,
            username: "alice",
            password: "secret",
            appToken: nil
        )
        let action = episodeAction(timestamp: 1, position: 10, device: await stateStore.deviceID())
        try stateStore.stageEpisodeAction(action)

        let service = makeService(library: library, stateStore: stateStore, transport: transport)
        await service.restore()
        await service.syncNow()

        let events = await transport.events()
        XCTAssertEqual(events, [.pullSubscriptions(0), .pullActions(0), .pushActions([action])])
        try await stateStore.absorbStagedEpisodeActions()
        let state = try await stateStore.loadState()
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
    }

    @MainActor
    func testDisconnectedMutationsAreJournaledAndUploadAfterConnecting() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = makeService(library: library, stateStore: stateStore, transport: transport)
        guard case let .followed(feedID) = try library.follow(podcast) else {
            throw SyncTestFailure.unexpectedFollowOutcome
        }
        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: true)

        XCTAssertEqual(try stateStore.stagedSubscriptionIntents().count, 1)
        XCTAssertEqual(try stateStore.stagedEpisodeActions().count, 1)

        await service.connect(serverURL: serverURL, username: "alice", secret: "secret")

        let uploads = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        let state = try await stateStore.loadState()
        XCTAssertTrue(state.pendingSubscriptionIntents.isEmpty)
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
        XCTAssertEqual(uploads.first?.first?.device, stateStore.deviceIDSnapshot())
    }

    @MainActor
    func testEpisodeStagingFailurePropagatesThroughLibraryMutation() async throws {
        let writer = SyncTestStateWriter()
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore(writer: writer.write)
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        writer.failAfterSuccessfulWrites(0)

        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        try withExtendedLifetime(service) {
            XCTAssertThrowsError(try library.setPlayed(episodeID, isPlayed: true)) {
                guard case .stateWrite? = $0 as? SyncTestFailure else {
                    return XCTFail("Expected staged action write failure")
                }
            }
            XCTAssertEqual(library.episode(id: episodeID)?.progress, 0)
            XCTAssertTrue(try stateStore.stagedEpisodeActions().isEmpty)

            XCTAssertNoThrow(try library.setPlayed(episodeID, isPlayed: true))
            XCTAssertEqual(library.episode(id: episodeID)?.progress, 100)
            XCTAssertEqual(try stateStore.stagedEpisodeActions().map(\.position), [100])
        }
    }

    @MainActor
    func testAppliesRemoteSubscriptionAddThenRemoval() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        await transport.setSubscriptions(.init(add: [remoteFeedURL.absoluteString], remove: [], timestamp: 4))

        await service.syncNow()

        XCTAssertEqual(library.snapshot.podcasts.map(\.requestedURL), [remoteFeedURL])
        let addedState = try await stateStore.loadState()
        XCTAssertEqual(addedState.subscriptionCursor, 4)

        await transport.setSubscriptions(.init(add: [], remove: [remoteFeedURL.absoluteString], timestamp: 5))
        await service.syncNow()

        XCTAssertTrue(library.snapshot.podcasts.isEmpty)
        let removedState = try await stateStore.loadState()
        XCTAssertEqual(removedState.subscriptionCursor, 5)
    }

    @MainActor
    func testSkipsInvalidRemoteFeedAndCommitsValidSubscription() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        await transport.setSubscriptions(
            .init(add: ["http://rss.test/feed.xml", remoteFeedURL.absoluteString], remove: [], timestamp: 4)
        )

        await service.syncNow()

        let state = try await stateStore.loadState()
        XCTAssertEqual(library.snapshot.podcasts.map(\.requestedURL), [remoteFeedURL])
        XCTAssertEqual(state.subscriptionCursor, 4)
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    func testPendingLocalSubscriptionShadowsRemoteConflict() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        _ = try library.applyRemoteFollow(podcast)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        _ = try await stateStore.enqueueSubscriptionIntent(podcast: remoteFeedURL.absoluteString, operation: .follow)
        await transport.setSubscriptions(.init(add: [], remove: [remoteFeedURL.absoluteString], timestamp: 4))

        await service.syncNow()

        XCTAssertEqual(library.snapshot.podcasts.map(\.requestedURL), [remoteFeedURL])
        let conflictEvents = await transport.events()
        XCTAssertTrue(conflictEvents.contains(.pushSubscriptions(add: [remoteFeedURL.absoluteString], remove: [])))
    }

    @MainActor
    func testPendingUnfollowSkipsUnavailableRemoteFeedAndUploadsEpisodeAction() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let action = episodeAction(timestamp: 1, position: 10)
        _ = try await stateStore.enqueueSubscriptionIntent(
            podcast: remoteFeedURL.absoluteString,
            operation: .unfollow
        )
        _ = try await stateStore.enqueueEpisodeAction(action)
        SyncRSSURLProtocol.configure(data: Data(), statusCode: 500)
        await transport.setSubscriptions(.init(add: [remoteFeedURL.absoluteString], remove: [], timestamp: 1))

        await service.syncNow()

        let events = await transport.events()
        let state = try await stateStore.loadState()
        XCTAssertEqual(
            events,
            [
                .pullSubscriptions(0),
                .pushSubscriptions(add: [], remove: [remoteFeedURL.absoluteString]),
                .pullActions(0),
                .pushActions([action])
            ]
        )
        XCTAssertTrue(state.pendingSubscriptionIntents.isEmpty)
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    func testAppliesNewPartialAndCompletedRemotePlayback() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        try library.setPlayback(current: episodeID, position: 40)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)

        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: 1, action: "new", position: 40)],
                serverTimestamp: 1
            )
        )
        await service.syncNow()
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 0)

        await transport.setActions(
            .init(actions: [episodeAction(timestamp: 2, position: 23)], serverTimestamp: 2)
        )
        await service.syncNow()
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 23)

        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: 3, position: 95, total: 100)],
                serverTimestamp: 3
            )
        )
        await service.syncNow()
        let completedPosition = try XCTUnwrap(library.episode(id: episodeID)?.progress)
        XCTAssertTrue(ProgressRules.isComplete(position: completedPosition, duration: 100))
        let actionState = try await stateStore.loadState()
        XCTAssertEqual(actionState.actionCursor, 3)
    }

    @MainActor
    func testBackfillUsesZeroOnceForExistingActionCursor() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        try await stateStore.replaceState(with: GPodderDurableState(actionCursor: 99))
        let service = try await activatedService(
            library: library,
            stateStore: stateStore,
            transport: transport
        )
        await transport.setActions(
            .init(actions: [episodeAction(timestamp: 20, position: 23)], serverTimestamp: 20)
        )

        await service.syncNow()

        let firstState = try await stateStore.loadState()
        XCTAssertEqual(library.episode(id: EpisodeID(feedID: feedID, guid: "episode"))?.progress, 23)
        XCTAssertEqual(firstState.actionCursor, 20)
        await transport.setActions(
            .init(actions: [episodeAction(timestamp: 21, position: 45)], serverTimestamp: 21)
        )

        await service.syncNow()

        let actionPulls = await transport.events().compactMap { event -> Int? in
            guard case let .pullActions(cursor) = event else { return nil }
            return cursor
        }
        XCTAssertEqual(actionPulls, [0, 20])
        let secondState = try await stateStore.loadState()
        XCTAssertEqual(secondState.actionCursor, 21)
    }

    @MainActor
    func testFailedActionReconciliationCommitRepullsConflictWithoutPushingStaleAction() async throws {
        let stateWriter = SyncTestStateWriter()
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        _ = try followedPodcast(in: library)
        let stateStore = makeStateStore(writer: stateWriter.write)
        try await stateStore.replaceState(with: GPodderDurableState(actionCursor: 7))
        await stateStore.markActionImportCurrent()
        let action = episodeAction(timestamp: 1, position: 23)
        _ = try await stateStore.enqueueEpisodeAction(action)
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        await transport.setActions(
            .init(actions: [episodeAction(timestamp: 2, position: 45)], serverTimestamp: 20)
        )
        stateWriter.failAfterSuccessfulWrites(3)

        await service.syncNow()

        let failedState = try await stateStore.loadState()
        XCTAssertEqual(failedState.actionCursor, 7)
        XCTAssertEqual(failedState.pendingEpisodeActions.map(\.action), [action])
        XCTAssertNotNil(service.errorMessage)

        await service.syncNow()

        let actionPulls = await transport.events().compactMap { event -> Int? in
            guard case let .pullActions(cursor) = event else { return nil }
            return cursor
        }
        XCTAssertEqual(actionPulls, [7, 7])
        let pushActions = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        XCTAssertTrue(pushActions.isEmpty)
        let finalState = try await stateStore.loadState()
        XCTAssertEqual(finalState.actionCursor, 20)
        XCTAssertTrue(finalState.pendingEpisodeActions.isEmpty)
    }

    @MainActor
    func testSameDeviceEchoAcknowledgesWithoutUploadingAgain() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let deviceID = await stateStore.deviceID()
        let local = episodeAction(timestamp: 1, position: 11)
        _ = try await stateStore.enqueueEpisodeAction(local)
        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: 1, position: 11, device: deviceID)],
                serverTimestamp: 1
            )
        )

        await service.syncNow()

        let acknowledgedState = try await stateStore.loadState()
        let acknowledgementEvents = await transport.events()
        XCTAssertTrue(acknowledgedState.pendingEpisodeActions.isEmpty)
        XCTAssertFalse(acknowledgementEvents.contains { event in
            if case .pushActions = event { return true }
            return false
        })
    }

    @MainActor
    func testCursorCommitsOnlyAfterRemoteFeedApplies() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        SyncRSSURLProtocol.configure(data: Data(), statusCode: 500)
        await transport.setSubscriptions(.init(add: [remoteFeedURL.absoluteString], remove: [], timestamp: 4))

        await service.syncNow()

        let failedFeedState = try await stateStore.loadState()
        XCTAssertEqual(failedFeedState.subscriptionCursor, 0)
        XCTAssertNil(service.lastSuccessfulSync)
        XCTAssertNotNil(service.errorMessage)
    }

    @MainActor
    func testSubscriptionCursorDoesNotRegressForLegacyResponse() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        try await stateStore.updateState { $0.subscriptionCursor = 10 }
        await transport.setSubscriptions(.init(add: [], remove: [], timestamp: 0))

        await service.syncNow()

        let state = try await stateStore.loadState()
        XCTAssertEqual(state.subscriptionCursor, 10)
    }

    @MainActor
    func testLocalPlayedMutationAutomaticallyPushesAndAcknowledges() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let deviceID = await stateStore.deviceID()
        let startedAt = Int(Date().timeIntervalSince1970)
        let remoteTimestamp = startedAt + 60
        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: remoteTimestamp, action: "download")],
                serverTimestamp: remoteTimestamp
            )
        )

        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: true)

        let pushedActions = await transport.waitForActionPush()
        await service.syncNow()
        let events = await transport.events()
        let pullIndex = try XCTUnwrap(events.firstIndex { event in
            if case .pullActions = event { return true }
            return false
        })
        let pushIndex = try XCTUnwrap(events.firstIndex { event in
            if case .pushActions = event { return true }
            return false
        })
        XCTAssertLessThan(pullIndex, pushIndex)

        let action = try XCTUnwrap(pushedActions.first)
        XCTAssertEqual(pushedActions.count, 1)
        XCTAssertEqual(action.podcast, remoteFeedURL.absoluteString)
        XCTAssertEqual(action.episode, "https://cdn.test/episode.mp3")
        XCTAssertEqual(action.guid, "episode")
        XCTAssertEqual(action.action, "play")
        XCTAssertGreaterThanOrEqual(action.timestamp, startedAt)
        XCTAssertLessThanOrEqual(action.timestamp, Int(Date().timeIntervalSince1970))
        XCTAssertEqual(action.position, 100)
        XCTAssertEqual(action.started, 0)
        XCTAssertEqual(action.total, 100)
        XCTAssertEqual(action.device, deviceID)
        let state = try await stateStore.loadState()
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
    }

    @MainActor
    func testStagedPlaybackMutationShadowsOlderRemoteActionUntilUploaded() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextActionPull()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let episodeID = EpisodeID(feedID: feedID, guid: "episode")
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        await transport.setActions(.init(actions: [episodeAction(timestamp: 1, position: 23)], serverTimestamp: 1))

        let sync = Task { await service.syncNow() }
        await transport.waitForActionPull()
        try library.setPlayed(episodeID, isPlayed: true)
        XCTAssertEqual(try stateStore.stagedEpisodeActions().count, 1)
        await Task.yield()
        await transport.releaseActionPull()
        await sync.value

        let uploads = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        XCTAssertEqual(library.episode(id: episodeID)?.progress, 100)
        XCTAssertEqual(uploads.count, 1)
        XCTAssertEqual(uploads.first?.first?.action, "play")
        XCTAssertEqual(uploads.first?.first?.position, 100)
    }

    @MainActor
    func testLocalUnplayedMutationAutomaticallyPushesNewActionAndAcknowledges() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let deviceID = await stateStore.deviceID()
        let remoteTimestamp = Int(Date().timeIntervalSince1970) + 60
        try library.applyRemoteEpisodeActions([
            episodeAction(timestamp: remoteTimestamp, position: 100)
        ])
        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: remoteTimestamp, action: "delete")],
                serverTimestamp: remoteTimestamp
            )
        )

        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: false)

        let pushedActions = await transport.waitForActionPush()
        await service.syncNow()

        let action = try XCTUnwrap(pushedActions.first)
        XCTAssertEqual(pushedActions.count, 1)
        XCTAssertEqual(action.podcast, remoteFeedURL.absoluteString)
        XCTAssertEqual(action.episode, "https://cdn.test/episode.mp3")
        XCTAssertEqual(action.guid, "episode")
        XCTAssertEqual(action.action, "new")
        XCTAssertEqual(action.position, 0)
        XCTAssertEqual(action.started, 0)
        XCTAssertEqual(action.total, 100)
        XCTAssertEqual(action.device, deviceID)
        let state = try await stateStore.loadState()
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
    }

    @MainActor
    func testFailedLocalActionUploadRetriesOnLaterSync() async throws {
        let transport = SyncTestTransport()
        await transport.failActionPushes()
        await transport.holdNextActionPush()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let remoteTimestamp = Int(Date().timeIntervalSince1970) + 60
        await transport.setActions(
            .init(
                actions: [episodeAction(timestamp: remoteTimestamp, action: "download")],
                serverTimestamp: remoteTimestamp
            )
        )

        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: true)

        let firstAttempt = await transport.waitForActionPush()
        await transport.releaseActionPush()
        await transport.waitForActionPushFailure()

        let failedState = try await stateStore.loadState()
        XCTAssertEqual(failedState.pendingEpisodeActions.map(\.action), firstAttempt)
        XCTAssertTrue(service.isConnected)
        XCTAssertNotNil(service.errorMessage)

        await transport.allowActionPushes()
        await service.syncNow()

        let uploads = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        let finalState = try await stateStore.loadState()
        XCTAssertEqual(uploads, [firstAttempt, firstAttempt])
        XCTAssertTrue(finalState.pendingEpisodeActions.isEmpty)
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    func testRejectedNextcloudActionsAreAcknowledgedWithoutPoisoningFutureSyncs() async throws {
        let transport = SyncTestTransport()
        await transport.rejectActionTypes(["download", "delete"])
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let play = episodeAction(timestamp: 1, position: 15)
        let download = episodeAction(timestamp: 2, action: "download")
        let delete = episodeAction(
            timestamp: 3,
            action: "delete",
            episode: "https://cdn.test/other-episode.mp3",
            guid: "other-episode"
        )
        _ = try await stateStore.enqueueEpisodeAction(play)
        _ = try await stateStore.enqueueEpisodeAction(download)
        _ = try await stateStore.enqueueEpisodeAction(delete)

        await service.syncNow()
        await service.syncNow()

        let uploads = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        let state = try await stateStore.loadState()
        XCTAssertEqual(uploads, [[play, download, delete]])
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    func testFailedActionUploadRetainsOutboxForRetry() async throws {
        let transport = SyncTestTransport()
        await transport.failActionPushes()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let action = episodeAction(timestamp: 1, position: 15)
        _ = try await stateStore.enqueueEpisodeAction(action)
        await transport.setActions(.init(actions: [], serverTimestamp: 7))

        await service.syncNow()

        let state = try await stateStore.loadState()
        XCTAssertEqual(state.pendingEpisodeActions.map(\.action), [action])
        XCTAssertEqual(state.actionCursor, 7)
        XCTAssertNotNil(service.errorMessage)
    }

    @MainActor
    func testConcurrentSyncTriggersCoalesceToOneFollowUpTransaction() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextSubscriptionPull()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)

        let first = Task { await service.syncNow() }
        await transport.waitForSubscriptionPull()
        let second = Task { await service.syncNow() }
        await Task.yield()
        await transport.releaseSubscriptionPull()
        await first.value
        await second.value

        let events = await transport.events()
        let pulls = events.filter { event in
            if case .pullSubscriptions = event { return true }
            return false
        }
        XCTAssertEqual(pulls.count, 2)
    }

    @MainActor
    func testExplicitDisconnectClearsMutationsStagedDuringCancellation() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextSubscriptionPull()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        _ = try await stateStore.enqueueEpisodeAction(episodeAction(timestamp: 1))

        let sync = Task { await service.syncNow() }
        await transport.waitForSubscriptionPull()
        let disconnect = Task { await service.disconnect() }
        await transport.waitForSubscriptionPullCancellation()
        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: true)
        XCTAssertEqual(try stateStore.stagedEpisodeActions().count, 1)
        await transport.releaseSubscriptionPull()
        await disconnect.value
        await sync.value

        let disconnectedState = try await stateStore.loadState()
        let disconnectedCredentials = try await stateStore.credentials()
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(service.configuration)
        XCTAssertTrue(disconnectedState.pendingEpisodeActions.isEmpty)
        XCTAssertEqual(disconnectedState.actionCursor, 0)
        XCTAssertNil(disconnectedCredentials.password)

        await service.connect(serverURL: serverURL, username: "bob", secret: "new-secret")

        let events = await transport.events()
        XCTAssertEqual(service.configuration?.username, "bob")
        XCTAssertFalse(events.contains { event in
            if case .pushActions = event { return true }
            return false
        })
    }

    @MainActor
    func testAccountReplacementClearsMutationsStagedForOldAccount() async throws {
        let transport = SyncTestTransport()
        await transport.holdNextSubscriptionPull()
        let library = try LibraryStore(inMemory: true)
        let feedID = try followedPodcast(in: library)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)

        let sync = Task { await service.syncNow() }
        await transport.waitForSubscriptionPull()
        let replacement = Task {
            await service.connect(serverURL: serverURL, username: "bob", secret: "new-secret")
        }
        await transport.waitForSubscriptionPullCancellation()
        try library.setPlayed(EpisodeID(feedID: feedID, guid: "episode"), isPlayed: true)
        XCTAssertEqual(try stateStore.stagedEpisodeActions().count, 1)
        await transport.releaseSubscriptionPull()
        await replacement.value
        await sync.value

        let events = await transport.events()
        XCTAssertEqual(service.configuration?.username, "bob")
        XCTAssertFalse(events.contains { if case .pushActions = $0 { true } else { false } })
    }

    @MainActor
    func testNewAccountWaitsForFailedDisconnectCleanup() async throws {
        let transport = SyncTestTransport()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        _ = try await stateStore.saveConfiguration(
            serverURL: serverURL,
            username: "alice",
            password: "old-secret",
            appToken: nil
        )
        _ = try await stateStore.enqueueEpisodeAction(episodeAction(timestamp: 1, position: 10))
        let service = makeService(library: library, stateStore: stateStore, transport: transport)
        await service.restore()
        secrets.removalError = .secretRemoval

        await service.disconnect()
        await service.connect(serverURL: serverURL, username: "bob", secret: "new-secret")

        let blockedConfiguration = await stateStore.configuration()
        let blockedCredentials = try await stateStore.credentials()
        let cleanupRequired = await stateStore.needsDisconnectCleanup()
        let blockedEvents = await transport.events()
        XCTAssertFalse(service.isConnected)
        XCTAssertNil(service.configuration)
        XCTAssertNil(blockedConfiguration)
        XCTAssertEqual(blockedCredentials.password, "old-secret")
        XCTAssertTrue(cleanupRequired)
        XCTAssertFalse(blockedEvents.contains { if case .pushActions = $0 { true } else { false } })

        secrets.removalError = nil
        await service.connect(serverURL: serverURL, username: "bob", secret: "new-secret")

        let configuration = await stateStore.configuration()
        let credentials = try await stateStore.credentials()
        let cleanupRetryRequired = await stateStore.needsDisconnectCleanup()
        let events = await transport.events()
        XCTAssertTrue(service.isConnected)
        XCTAssertEqual(configuration?.username, "bob")
        XCTAssertEqual(credentials.password, "new-secret")
        XCTAssertFalse(cleanupRetryRequired)
        XCTAssertFalse(events.contains { if case .pushActions = $0 { true } else { false } })
    }

    @MainActor
    func testQueuedSyncRunsAfterFailedTransaction() async throws {
        let transport = SyncTestTransport()
        await transport.failNextActionPush()
        await transport.holdNextActionPush()
        let library = try LibraryStore(inMemory: true)
        let stateStore = makeStateStore()
        let service = try await activatedService(library: library, stateStore: stateStore, transport: transport)
        let action = episodeAction(timestamp: 1)
        _ = try await stateStore.enqueueEpisodeAction(action)

        let first = Task { await service.syncNow() }
        _ = await transport.waitForActionPush()
        let queued = Task { await service.syncNow() }
        await Task.yield()
        await transport.releaseActionPush()
        await transport.waitForActionPushFailure()
        await first.value
        await queued.value

        let uploads = await transport.events().compactMap { event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }
        let state = try await stateStore.loadState()
        XCTAssertEqual(uploads, [[action], [action]])
        XCTAssertTrue(state.pendingEpisodeActions.isEmpty)
        XCTAssertNil(service.errorMessage)
    }

    @MainActor
    private func activatedService(
        library: LibraryStore,
        stateStore: GPodderStateStore,
        transport: SyncTestTransport
    ) async throws -> GPodderSyncService {
        _ = try await stateStore.saveConfiguration(
            serverURL: serverURL,
            username: "alice",
            password: "secret",
            appToken: nil
        )
        let service = makeService(library: library, stateStore: stateStore, transport: transport)
        await service.restore()
        return service
    }

    @MainActor
    private func makeService(
        library: LibraryStore,
        stateStore: GPodderStateStore,
        transport: SyncTestTransport
    ) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            stateStore: stateStore,
            rssClient: RSSClient(session: makeRSSSession()),
            transportFactory: { _, _ in transport }
        )
    }

    private func makeStateStore() -> GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory)
    }

    private func makeStateStore(
        writer: @escaping @Sendable (Data, URL) throws -> Void
    ) -> GPodderStateStore {
        GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: writer
        )
    }

    private func makeRSSSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SyncRSSURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @MainActor
    private func followedPodcast(in library: LibraryStore) throws -> FeedID {
        guard case let .followed(feedID) = try library.applyRemoteFollow(podcast) else {
            throw SyncTestFailure.unexpectedFollowOutcome
        }
        return feedID
    }

    private func episodeAction(
        timestamp: Int,
        action: String = "play",
        episode: String = "https://cdn.test/episode.mp3",
        guid: String = "episode",
        position: Int? = nil,
        total: Int? = 100,
        device: String? = nil
    ) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: remoteFeedURL.absoluteString,
            episode: episode,
            guid: guid,
            action: action,
            timestamp: timestamp,
            position: position,
            total: total,
            device: device
        )
    }

    private var serverURL: URL {
        URL(string: "https://sync.test")!
    }

    private var remoteFeedURL: URL {
        URL(string: "https://rss.test/feed.xml")!
    }

    private var podcast: Podcast {
        Podcast(
            requestedURL: remoteFeedURL,
            effectiveURL: remoteFeedURL,
            title: "Remote",
            episodes: [
                Episode(
                    guid: "episode",
                    title: "Episode",
                    enclosureURL: URL(string: "https://cdn.test/episode.mp3")!,
                    duration: 100
                )
            ]
        )
    }

    private static let feedPrefix: String = "<rss version=\"2.0\"><channel><title>Remote</title>"
    private static let firstEpisode: String =
        "<item><title>Episode</title><guid>episode</guid>" +
        "<enclosure url=\"https://cdn.test/episode.mp3\"/></item>"
    private static let secondEpisode: String =
        "<item><title>Episode Two</title><guid>episode-two</guid>" +
        "<enclosure url=\"https://cdn.test/episode-two.mp3\"/></item>"
    private static let feedXML: String = feedPrefix + firstEpisode + secondEpisode + "</channel></rss>"
    private static let feedData = Data(feedXML.utf8)
}

private enum SyncTestFailure: Error {
    case unexpectedFollowOutcome
    case connection
    case upload
    case stateWrite
    case secretRemoval
}

private final class SyncTestStateWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var remainingSuccessfulWrites: Int?

    func failAfterSuccessfulWrites(_ count: Int) {
        lock.withLock { remainingSuccessfulWrites = count }
    }

    func write(_ data: Data, to url: URL) throws {
        let shouldFail = lock.withLock {
            guard let remaining = remainingSuccessfulWrites else { return false }
            guard remaining == 0 else {
                remainingSuccessfulWrites = remaining - 1
                return false
            }
            remainingSuccessfulWrites = nil
            return true
        }
        if shouldFail { throw SyncTestFailure.stateWrite }
        try data.write(to: url, options: .atomic)
    }
}

private actor SyncTestTransport: GPodderTransport {
    enum Event: Equatable, Sendable {
        case testConnection
        case pullSubscriptions(Int)
        case pushSubscriptions(add: [String], remove: [String])
        case pullActions(Int)
        case pushActions([GPodderEpisodeAction])
    }

    private var eventLog: [Event] = []
    private var subscriptions = GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 0)
    private var actions = GPodderEpisodeActionPullResult(actions: [], serverTimestamp: nil)
    private var actionPushFails = false
    private var rejectedActionTypes: Set<String> = []
    private var nextActionPushFails = false
    private var connectionTestsFail = false
    private var nextConnectionTestFails = false
    private var holdConnectionTest = false
    private var connectionTestStarted: CheckedContinuation<Void, Never>?
    private var connectionTestRelease: CheckedContinuation<Void, Never>?
    private var connectionTestCancellation: CheckedContinuation<Void, Never>?
    private var connectionTestWasCancelled = false
    private var holdSubscriptionPull = false
    private var holdActionPull = false
    private var holdActionPush = false
    private var pullStarted: CheckedContinuation<Void, Never>?
    private var pullRelease: CheckedContinuation<Void, Never>?
    private var pullCancellation: CheckedContinuation<Void, Never>?
    private var subscriptionPullWasCancelled = false
    private var actionPullStarted: CheckedContinuation<Void, Never>?
    private var actionPullRelease: CheckedContinuation<Void, Never>?
    private var actionPushStarted: CheckedContinuation<[GPodderEpisodeAction], Never>?
    private var actionPushRelease: CheckedContinuation<Void, Never>?
    private var actionPushFailure: CheckedContinuation<Void, Never>?
    private var actionPushDidFail = false

    func testConnection() async throws {
        eventLog.append(.testConnection)
        connectionTestStarted?.resume()
        connectionTestStarted = nil
        let shouldFail = connectionTestsFail || nextConnectionTestFails
        nextConnectionTestFails = false
        if holdConnectionTest {
            holdConnectionTest = false
            await withTaskCancellationHandler(
                operation: { await withCheckedContinuation { connectionTestRelease = $0 } },
                onCancel: { Task { await self.recordConnectionTestCancellation() } }
            )
        }
        if shouldFail { throw SyncTestFailure.connection }
    }

    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult {
        eventLog.append(.pullSubscriptions(since))
        pullStarted?.resume()
        pullStarted = nil
        if holdSubscriptionPull {
            holdSubscriptionPull = false
            await withTaskCancellationHandler(
                operation: {
                    await withCheckedContinuation { pullRelease = $0 }
                },
                onCancel: {
                    Task { await self.recordSubscriptionPullCancellation() }
                }
            )
        }
        return subscriptions
    }

    func pushSubscriptions(add: [String], remove: [String]) async throws -> GPodderSubscriptionPushResult {
        eventLog.append(.pushSubscriptions(add: add, remove: remove))
        return GPodderSubscriptionPushResult(rewrites: [], serverTimestamp: nil)
    }

    func pullEpisodeActions(since: Int) async throws -> GPodderEpisodeActionPullResult {
        eventLog.append(.pullActions(since))
        actionPullStarted?.resume()
        actionPullStarted = nil
        if holdActionPull {
            holdActionPull = false
            await withCheckedContinuation { actionPullRelease = $0 }
        }
        return actions
    }

    func pushEpisodeActions(_ actions: [GPodderEpisodeAction]) async throws -> GPodderEpisodeActionPushResult {
        let shouldFail = actionPushFails || nextActionPushFails
        nextActionPushFails = false
        eventLog.append(.pushActions(actions))
        actionPushStarted?.resume(returning: actions)
        actionPushStarted = nil
        if holdActionPush {
            holdActionPush = false
            await withCheckedContinuation { actionPushRelease = $0 }
        }
        if shouldFail {
            actionPushDidFail = true
            actionPushFailure?.resume()
            actionPushFailure = nil
            throw SyncTestFailure.upload
        }
        return GPodderEpisodeActionPushResult(
            rewrites: [],
            serverTimestamp: nil,
            rejectedActions: actions.filter { rejectedActionTypes.contains($0.action) }
        )
    }

    func setSubscriptions(_ subscriptions: GPodderSubscriptionPullResult) {
        self.subscriptions = subscriptions
    }

    func setActions(_ actions: GPodderEpisodeActionPullResult) {
        self.actions = actions
    }

    func rejectActionTypes(_ types: Set<String>) {
        rejectedActionTypes = types
    }

    func failActionPushes() {
        actionPushFails = true
        actionPushDidFail = false
    }

    func failNextActionPush() {
        nextActionPushFails = true
        actionPushDidFail = false
    }

    func allowActionPushes() {
        actionPushFails = false
    }

    func failConnectionTests() {
        connectionTestsFail = true
    }
    func failNextConnectionTest() {
        nextConnectionTestFails = true
    }
    func holdNextConnectionTest() {
        holdConnectionTest = true
        connectionTestWasCancelled = false
    }

    func holdNextSubscriptionPull() {
        holdSubscriptionPull = true
        subscriptionPullWasCancelled = false
    }

    func holdNextActionPull() {
        holdActionPull = true
    }

    func holdNextActionPush() {
        holdActionPush = true
    }

    func waitForSubscriptionPull() async {
        guard !eventLog.contains(where: { if case .pullSubscriptions = $0 { true } else { false } }) else {
            return
        }
        await withCheckedContinuation { pullStarted = $0 }
    }

    func waitForSubscriptionPullCancellation() async {
        guard !subscriptionPullWasCancelled else { return }
        await withCheckedContinuation { pullCancellation = $0 }
    }
    func waitForConnectionTest() async {
        guard !eventLog.contains(.testConnection) else { return }
        await withCheckedContinuation { connectionTestStarted = $0 }
    }

    func waitForConnectionTestCancellation() async {
        guard !connectionTestWasCancelled else { return }
        await withCheckedContinuation { connectionTestCancellation = $0 }
    }

    func waitForActionPull() async {
        guard !eventLog.contains(where: { if case .pullActions = $0 { true } else { false } }) else {
            return
        }
        await withCheckedContinuation { actionPullStarted = $0 }
    }

    func waitForActionPush() async -> [GPodderEpisodeAction] {
        if let actions = eventLog.reversed().compactMap({ event -> [GPodderEpisodeAction]? in
            guard case let .pushActions(actions) = event else { return nil }
            return actions
        }).first {
            return actions
        }
        return await withCheckedContinuation { actionPushStarted = $0 }
    }

    func releaseActionPush() {
        actionPushRelease?.resume()
        actionPushRelease = nil
    }

    func releaseActionPull() {
        actionPullRelease?.resume()
        actionPullRelease = nil
    }

    func waitForActionPushFailure() async {
        guard !actionPushDidFail else { return }
        await withCheckedContinuation { actionPushFailure = $0 }
    }

    func releaseSubscriptionPull() {
        pullRelease?.resume()
        pullRelease = nil
    }
    func releaseConnectionTest() {
        connectionTestRelease?.resume()
        connectionTestRelease = nil
    }

    private func recordSubscriptionPullCancellation() {
        subscriptionPullWasCancelled = true
        pullCancellation?.resume()
        pullCancellation = nil
    }
    private func recordConnectionTestCancellation() {
        connectionTestWasCancelled = true
        connectionTestCancellation?.resume()
        connectionTestCancellation = nil
    }

    func events() -> [Event] {
        eventLog
    }
}

private final class SyncRSSURLProtocol: URLProtocol {
    private static let state = SyncRSSURLProtocolState()

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "rss.test"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let response = Self.state.response(for: request.url)
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let httpResponse = HTTPURLResponse(
            url: url,
            statusCode: response.statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func configure(data: Data, statusCode: Int = 200) {
        state.configure(data: data, statusCode: statusCode)
    }
    static func holdNextResponse() {
        state.holdNextResponse()
    }

    static func waitForHeldResponse() async {
        await state.waitForHeldResponse()
    }

    static func releaseHeldResponse() {
        state.releaseHeldResponse()
    }

    static func reset() {
        configure(data: Data())
    }
}

private final class SyncRSSURLProtocolState: @unchecked Sendable {
    struct Response {
        let data: Data
        let statusCode: Int
    }

    private let condition = NSCondition()
    private var data = Data()
    private var statusCode = 200
    private var shouldHoldResponse = false
    private var responseHeld = false
    private var responseStarted: CheckedContinuation<Void, Never>?

    func configure(data: Data, statusCode: Int) {
        condition.lock()
        self.data = data
        self.statusCode = statusCode
        condition.unlock()
    }

    func holdNextResponse() {
        condition.lock()
        shouldHoldResponse = true
        condition.unlock()
    }

    func waitForHeldResponse() async {
        await withCheckedContinuation { continuation in
            condition.lock()
            if responseHeld {
                continuation.resume()
            } else {
                responseStarted = continuation
            }
            condition.unlock()
        }
    }

    func releaseHeldResponse() {
        condition.lock()
        responseHeld = false
        condition.broadcast()
        condition.unlock()
    }

    func response(for _: URL?) -> Response {
        condition.lock()
        if shouldHoldResponse {
            shouldHoldResponse = false
            responseHeld = true
            responseStarted?.resume()
            responseStarted = nil
            while responseHeld {
                condition.wait()
            }
        }
        let response = Response(data: data, statusCode: statusCode)
        condition.unlock()
        return response
    }
}

private final class SyncTestSecrets: GPodderSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    var removalError: SyncTestFailure?

    func value(for key: String) throws -> String? {
        values[key]
    }

    func set(_ value: String, for key: String) throws {
        values[key] = value
    }

    func removeValue(for key: String) throws {
        if let removalError { throw removalError }
        values.removeValue(forKey: key)
    }
}

// swiftlint:enable file_length
