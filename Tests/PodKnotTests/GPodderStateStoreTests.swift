import Foundation
import XCTest
@testable import PodKnot

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
final class GPodderStateStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var secrets: TestSecrets!

    override func setUpWithError() throws {
        suiteName = "GPodderStateStoreTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        secrets = TestSecrets()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        suiteName = nil
        defaults = nil
        directory = nil
        secrets = nil
    }

    func testRoundTripPersistsConfigurationAndStateWithoutSecrets() async throws {
        let store = makeStore()
        let configuration = try await store.saveConfiguration(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "yurii",
            password: "password-secret",
            appToken: "token-secret"
        )
        let episode = makeAction(timestamp: 12)
        let intent = try await store.enqueueSubscriptionIntent(
            podcast: episode.podcast,
            operation: .follow
        )
        let pending = try await store.enqueueEpisodeAction(episode)
        try await store.recordRemoteInbox(
            subscriptions: GPodderSubscriptionPullResult(add: [episode.podcast], remove: [], timestamp: 18),
            episodeActions: GPodderEpisodeActionPullResult(actions: [episode], serverTimestamp: 19)
        )
        let state = try await store.updateState {
            $0.subscriptionCursor = 18
            $0.actionCursor = 19
            $0.lastSuccessfulSync = Date(timeIntervalSince1970: 20)
        }

        let reloaded = makeStore()
        let reloadedConfiguration = await reloaded.configuration()
        let reloadedCredentials = try await reloaded.credentials()
        let reloadedState = try await reloaded.loadState()
        let stateURL = await store.stateFileURL
        XCTAssertEqual(reloadedConfiguration, configuration)
        XCTAssertEqual(reloadedCredentials, GPodderCredentials(password: "password-secret", appToken: "token-secret"))
        XCTAssertEqual(reloadedState, state)
        XCTAssertEqual(state.pendingSubscriptionIntents, [intent])
        XCTAssertEqual(state.pendingEpisodeActions, [pending])

        let values = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        XCTAssertFalse(values.contains("password-secret"))
        XCTAssertFalse(values.contains("token-secret"))
        let stateJSON = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(stateJSON.contains("password-secret"))
        XCTAssertFalse(stateJSON.contains("token-secret"))
    }

    func testAtomicReplacementKeepsPriorStateWhenWriterFails() async throws {
        let writer = FailingWriter()
        let store = GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: { data, url in try writer.write(data, to: url) }
        )
        try await store.replaceState(with: GPodderDurableState(subscriptionCursor: 1))

        writer.shouldFail = true
        do {
            try await store.replaceState(with: GPodderDurableState(subscriptionCursor: 2))
            XCTFail("Expected the injected writer to fail")
        } catch TestError.writeFailed {
        }

        let persisted = try await store.loadState()
        XCTAssertEqual(persisted.subscriptionCursor, 1)
    }

    func testStagedEpisodeActionSurvivesStoreRecreationAndAbsorbsOnce() async throws {
        let action = makeAction(timestamp: 1)
        let store = makeStore()
        try store.stageEpisodeAction(action)

        let reloaded = makeStore()
        try await reloaded.absorbStagedEpisodeActions()
        let absorbed = try await reloaded.loadState()
        try await reloaded.absorbStagedEpisodeActions()

        XCTAssertEqual(absorbed.pendingEpisodeActions.map(\.action), [action])
        let reloadedState = try await reloaded.loadState()
        XCTAssertEqual(reloadedState, absorbed)
    }

    func testStagedSubscriptionSurvivesRecreationAndCoalescesCanonicalFeeds() async throws {
        let writer = FailingWriter()
        let store = GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: { data, url in try writer.write(data, to: url) }
        )
        try store.stageSubscriptionIntent(
            podcast: "HTTPS://EXAMPLE.COM:443/feed.xml#fragment",
            operation: .follow
        )
        try store.stageSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .unfollow
        )

        let reloaded = GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: { data, url in try writer.write(data, to: url) }
        )
        let staged = try reloaded.stagedSubscriptionIntents()
        XCTAssertEqual(staged.map(\.podcast), ["https://example.com/feed.xml"])
        XCTAssertEqual(staged.map(\.operation), [.unfollow])

        writer.shouldFailSubscriptionJournalWrites = true
        do {
            try await reloaded.absorbStagedSubscriptionIntents()
            XCTFail("Expected journal removal to fail")
        } catch TestError.writeFailed {
        }

        let absorbed = try await reloaded.loadState()
        writer.shouldFailSubscriptionJournalWrites = false
        try await reloaded.absorbStagedSubscriptionIntents()

        XCTAssertEqual(absorbed.pendingSubscriptionIntents.map(\.podcast), ["https://example.com/feed.xml"])
        XCTAssertEqual(absorbed.pendingSubscriptionIntents.map(\.operation), [.unfollow])
        let finalState = try await reloaded.loadState()
        XCTAssertEqual(finalState, absorbed)
        XCTAssertTrue(try reloaded.stagedSubscriptionIntents().isEmpty)
    }

    func testSubscriptionOutboxCanonicalizesEquivalentFeeds() async throws {
        let store = makeStore()
        _ = try await store.enqueueSubscriptionIntent(
            podcast: "HTTPS://EXAMPLE.COM:443/feed.xml#fragment",
            operation: .follow
        )
        let latest = try await store.enqueueSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .unfollow
        )

        let state = try await store.loadState()
        XCTAssertEqual(state.pendingSubscriptionIntents, [latest])
        XCTAssertEqual(latest.podcast, "https://example.com/feed.xml")
    }

    func testAbsorbIsIdempotentAfterJournalRemovalFailure() async throws {
        let writer = FailingWriter()
        let store = GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: { data, url in try writer.write(data, to: url) }
        )
        let action = makeAction(timestamp: 1)
        try store.stageEpisodeAction(action)
        writer.shouldFailJournalWrites = true

        do {
            try await store.absorbStagedEpisodeActions()
            XCTFail("Expected journal removal to fail")
        } catch TestError.writeFailed {
        }

        let absorbed = try await store.loadState()
        writer.shouldFailJournalWrites = false
        try await store.absorbStagedEpisodeActions()

        XCTAssertEqual(absorbed.pendingEpisodeActions.map(\.action), [action])
        let state = try await store.loadState()
        XCTAssertEqual(state, absorbed)
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)
    }

    func testStagedActionsKeepLatestIntentPerDomain() async throws {
        let store = makeStore()
        try store.stageEpisodeAction(makeAction(timestamp: 1, action: "play"))
        try store.stageEpisodeAction(makeAction(timestamp: 1, action: "download"))
        let new = makeAction(timestamp: 2, action: "new")
        let delete = makeAction(timestamp: 2, action: "delete")
        try store.stageEpisodeAction(new)
        try store.stageEpisodeAction(delete)

        XCTAssertEqual(try store.stagedEpisodeActions(), [new, delete])

        try await makeStore().absorbStagedEpisodeActions()
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)
        let state = try await makeStore().loadState()

        XCTAssertEqual(state.pendingEpisodeActions.map(\.action), [new, delete])
        XCTAssertEqual(state.nextGeneration, 2)
    }

    func testOutboxKeepsLatestIntentPerDomain() async throws {
        let store = makeStore()
        let played = try await store.enqueueEpisodeAction(makeAction(timestamp: 1, action: "play"))
        let downloaded = try await store.enqueueEpisodeAction(makeAction(timestamp: 1, action: "download"))

        let state = try await store.loadState()
        XCTAssertEqual(state.pendingEpisodeActions, [played, downloaded])

        let new = try await store.enqueueEpisodeAction(makeAction(timestamp: 2, action: "new"))
        let delete = try await store.enqueueEpisodeAction(makeAction(timestamp: 2, action: "delete"))

        let finalState = try await store.loadState()
        XCTAssertEqual(finalState.pendingEpisodeActions, [new, delete])
    }

    func testDisconnectClearsStagedMutations() async throws {
        let store = makeStore()
        try store.stageSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .follow
        )
        try store.stageEpisodeAction(makeAction(timestamp: 1))
        try await store.disconnect()
        XCTAssertTrue(try store.stagedSubscriptionIntents().isEmpty)
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)

        let reloaded = makeStore()
        try await reloaded.absorbStagedSubscriptionIntents()
        try await reloaded.absorbStagedEpisodeActions()
        let reloadedState = try await reloaded.loadState()
        XCTAssertTrue(reloadedState.pendingSubscriptionIntents.isEmpty)
        XCTAssertTrue(reloadedState.pendingEpisodeActions.isEmpty)
    }

    func testDeviceIDSnapshotIsStableAcrossStoreInstances() {
        let first = makeStore().deviceIDSnapshot()
        let second = makeStore().deviceIDSnapshot()
        XCTAssertEqual(first, second)
    }

    func testAcknowledgingOlderUploadsPreservesNewerMutations() async throws {
        let store = makeStore()
        let originalAction = try await store.enqueueEpisodeAction(makeAction(timestamp: 1))
        let replacementAction = try await store.enqueueEpisodeAction(makeAction(timestamp: 2))
        let originalIntent = try await store.enqueueSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .follow
        )
        let replacementIntent = try await store.enqueueSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .unfollow
        )

        try await store.acknowledgeEpisodeActions([originalAction])
        try await store.acknowledgeSubscriptionIntents([originalIntent])

        let state = try await store.loadState()
        XCTAssertEqual(state.pendingEpisodeActions, [replacementAction])
        XCTAssertEqual(state.pendingSubscriptionIntents, [replacementIntent])
    }

    func testActionImportMarkerPersistsWithoutChangingActionCursor() async throws {
        let store = makeStore()
        try await store.updateState { $0.actionCursor = 19 }

        let needsInitialBackfill = await store.needsActionImport()
        await store.markActionImportCurrent()
        let reloaded = makeStore()
        let needsBackfillAfterMarking = await reloaded.needsActionImport()
        let state = try await reloaded.loadState()

        XCTAssertTrue(needsInitialBackfill)
        XCTAssertFalse(needsBackfillAfterMarking)
        XCTAssertEqual(state.actionCursor, 19)
    }

    func testSaveConfigurationRollsBackPartialSecretUpdates() async throws {
        let store = makeStore()
        let original = try await store.saveConfiguration(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "yurii",
            password: "password-secret",
            appToken: "token-secret"
        )
        secrets.setErrors["appToken"] = .secretSetFailed

        do {
            _ = try await store.saveConfiguration(
                serverURL: URL(string: "https://other.example.com")!,
                username: "other",
                password: "new-password",
                appToken: "new-token"
            )
            XCTFail("Expected app token update to fail")
        } catch TestError.secretSetFailed {
        }

        let configuration = await store.configuration()
        let credentials = try await store.credentials()
        XCTAssertEqual(configuration, original)
        XCTAssertEqual(credentials, GPodderCredentials(password: "password-secret", appToken: "token-secret"))
    }

    func testMalformedStateAndJournalsAreQuarantinedAfterOneFailure() async throws {
        let store = makeStore()
        let malformed = Data("not json".utf8)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stateURL = await store.stateFileURL
        try malformed.write(to: stateURL)
        try malformed.write(to: directory.appendingPathComponent("episode-actions.json"))
        try malformed.write(to: directory.appendingPathComponent("subscription-intents.json"))

        do {
            _ = try await store.loadState()
            XCTFail("Expected malformed state to fail")
        } catch {
        }
        do {
            _ = try store.stagedEpisodeActions()
            XCTFail("Expected malformed action journal to fail")
        } catch {
        }
        do {
            _ = try store.stagedSubscriptionIntents()
            XCTFail("Expected malformed subscription journal to fail")
        } catch {
        }

        let recoveredState = try await store.loadState()
        XCTAssertEqual(recoveredState, GPodderDurableState())
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)
        XCTAssertTrue(try store.stagedSubscriptionIntents().isEmpty)
        let artifacts = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }
        XCTAssertEqual(artifacts.count, 3)
        for artifact in artifacts {
            XCTAssertEqual(try Data(contentsOf: artifact), malformed)
        }
    }

    func testDisconnectClearsConfigurationSecretsAndDurableState() async throws {
        let store = makeStore()
        _ = try await store.saveConfiguration(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "yurii",
            password: "password-secret",
            appToken: "token-secret"
        )
        _ = try await store.enqueueEpisodeAction(makeAction(timestamp: 1))
        try store.stageSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .follow
        )
        try store.stageEpisodeAction(makeAction(timestamp: 2))
        await store.markActionImportCurrent()
        let stateURL = await store.stateFileURL

        try await store.disconnect()

        let configuration = await store.configuration()
        let credentials = try await store.credentials()
        XCTAssertNil(configuration)
        XCTAssertEqual(credentials, GPodderCredentials(password: nil, appToken: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
        XCTAssertTrue(try store.stagedSubscriptionIntents().isEmpty)
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)
        let needsActionImport = await store.needsActionImport()
        XCTAssertTrue(needsActionImport)
    }

    func testDisconnectRetriesOnlyIncompleteCleanupSteps() async throws {
        let store = makeStore()
        let stateURL = try await prepareStoreForDisconnect(store)
        secrets.removalError = .secretRemovalFailed

        do {
            try await store.disconnect()
            XCTFail("Expected secret removal to fail")
        } catch TestError.secretRemovalFailed {
        }

        let reloaded = makeStore()
        let configuration = await reloaded.configuration()
        let credentials = try await reloaded.credentials()
        let needsActionImport = await reloaded.needsActionImport()
        let needsDisconnectCleanup = await reloaded.needsDisconnectCleanup()
        XCTAssertNil(configuration)
        XCTAssertEqual(credentials, GPodderCredentials(password: "password-secret", appToken: "token-secret"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
        XCTAssertTrue(try reloaded.stagedSubscriptionIntents().isEmpty)
        XCTAssertTrue(try reloaded.stagedEpisodeActions().isEmpty)
        XCTAssertTrue(needsActionImport)
        XCTAssertTrue(needsDisconnectCleanup)
        XCTAssertEqual(secrets.removedKeys, ["password", "appToken"])

        let stagedPodcast = "https://example.com/new-feed.xml"
        let stagedAction = makeAction(timestamp: 3, action: "new")
        try reloaded.stageSubscriptionIntent(podcast: stagedPodcast, operation: .follow)
        try reloaded.stageEpisodeAction(stagedAction)

        secrets.removalError = nil
        let retrying = makeStore()
        try await retrying.retryDisconnectCleanupIfNeeded()

        let clearedConfiguration = await retrying.configuration()
        let clearedCredentials = try await retrying.credentials()
        let cleanupRetryRequired = await retrying.needsDisconnectCleanup()
        XCTAssertNil(clearedConfiguration)
        XCTAssertEqual(clearedCredentials, GPodderCredentials(password: nil, appToken: nil))
        XCTAssertFalse(cleanupRetryRequired)
        XCTAssertEqual(
            try retrying.stagedSubscriptionIntents().map(\.podcast),
            [stagedPodcast]
        )
        XCTAssertEqual(try retrying.stagedEpisodeActions(), [stagedAction])
        XCTAssertEqual(secrets.removedKeys, ["password", "appToken", "password", "appToken"])
    }

    func testIncompleteDisconnectBoundaryIsRecoveredAfterRecreation() async throws {
        let store = makeStore()
        _ = try await prepareStoreForDisconnect(store)
        defaults.set(0, forKey: "gpodder.disconnectJournalGeneration")

        try await assertCleanupRetryPreservesNewMutations()
    }

    func testLegacyPendingCleanupMigratesBeforeNewMutations() async throws {
        let store = makeStore()
        _ = try await prepareStoreForDisconnect(store)
        defaults.set(true, forKey: "gpodder.disconnectCleanupRequired")

        try await assertCleanupRetryPreservesNewMutations()
    }

    func testCleanupRetryKeepsJournalGenerationMonotonic() async throws {
        defaults.set(4, forKey: "gpodder.journalGeneration")
        let store = makeStore()
        _ = try await prepareStoreForDisconnect(store)
        secrets.removalError = .secretRemovalFailed

        do {
            try await store.disconnect()
            XCTFail("Expected secret removal to fail")
        } catch TestError.secretRemovalFailed {
        }

        try store.stageSubscriptionIntent(
            podcast: "https://example.com/new-feed.xml",
            operation: .follow
        )
        try store.stageEpisodeAction(makeAction(timestamp: 3, action: "new"))
        secrets.removalError = nil
        try await store.retryDisconnectCleanupIfNeeded()

        _ = try await store.saveConfiguration(
            serverURL: URL(string: "https://other.example.com")!,
            username: "other",
            password: nil,
            appToken: nil
        )
        try await store.disconnect()

        XCTAssertTrue(try store.stagedSubscriptionIntents().isEmpty)
        XCTAssertTrue(try store.stagedEpisodeActions().isEmpty)
    }

    func testMalformedJournalDisconnectRetryPreservesPostFailureMutations() async throws {
        let store = makeStore()
        _ = try await prepareStoreForDisconnect(store)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("episode-actions.json"))

        do {
            try await store.disconnect()
            XCTFail("Expected malformed journal to fail")
        } catch {
        }

        try await assertCleanupRetryPreservesNewMutations()
    }

    private func assertCleanupRetryPreservesNewMutations() async throws {
        let staging = makeStore()
        let cleanupRequired = await staging.needsDisconnectCleanup()
        XCTAssertTrue(cleanupRequired)
        let stagedPodcast = "https://example.com/new-feed.xml"
        let stagedAction = makeAction(
            timestamp: 3,
            action: "new",
            podcast: stagedPodcast,
            episode: "https://example.com/new-episode.mp3"
        )
        try staging.stageSubscriptionIntent(podcast: stagedPodcast, operation: .follow)
        try staging.stageEpisodeAction(stagedAction)

        let retrying = makeStore()
        try await retrying.retryDisconnectCleanupIfNeeded()

        let cleanupRetryRequired = await retrying.needsDisconnectCleanup()
        XCTAssertFalse(cleanupRetryRequired)
        XCTAssertEqual(try retrying.stagedSubscriptionIntents().map(\.podcast), [stagedPodcast])
        XCTAssertEqual(try retrying.stagedEpisodeActions(), [stagedAction])
    }

    func testDisconnectRetryRemovesOnlyCapturedJournalEntriesAfterJournalFailure() async throws {
        let writer = FailingWriter()
        let store = makeStore(writer: writer)
        _ = try await prepareStoreForDisconnect(store)
        writer.shouldFailJournalWrites = true
        writer.shouldFailSubscriptionJournalWrites = true

        do {
            try await store.disconnect()
            XCTFail("Expected journal removal to fail")
        } catch TestError.writeFailed {
        }

        writer.shouldFailJournalWrites = false
        writer.shouldFailSubscriptionJournalWrites = false
        let stagedPodcast = "https://example.com/new-feed.xml"
        let stagedAction = makeAction(
            timestamp: 3,
            action: "new",
            podcast: stagedPodcast,
            episode: "https://example.com/new-episode.mp3"
        )
        try store.stageSubscriptionIntent(podcast: stagedPodcast, operation: .follow)
        try store.stageEpisodeAction(stagedAction)

        let retrying = makeStore(writer: writer)
        try await retrying.retryDisconnectCleanupIfNeeded()

        XCTAssertEqual(try retrying.stagedSubscriptionIntents().map(\.podcast), [stagedPodcast])
        XCTAssertEqual(try retrying.stagedEpisodeActions(), [stagedAction])
    }

    private func prepareStoreForDisconnect(_ store: GPodderStateStore) async throws -> URL {
        _ = try await store.saveConfiguration(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "yurii",
            password: "password-secret",
            appToken: "token-secret"
        )
        _ = try await store.enqueueEpisodeAction(makeAction(timestamp: 1))
        try store.stageSubscriptionIntent(
            podcast: "https://example.com/feed.xml",
            operation: .follow
        )
        try store.stageEpisodeAction(makeAction(timestamp: 2))
        await store.markActionImportCurrent()
        return await store.stateFileURL
    }

    private func makeStore() -> GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory)
    }

    private func makeStore(writer: FailingWriter) -> GPodderStateStore {
        GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: directory,
            writer: { data, url in try writer.write(data, to: url) }
        )
    }

    private func makeAction(
        timestamp: Int,
        action: String = "play",
        podcast: String = "https://example.com/feed.xml",
        episode: String = "https://example.com/episode.mp3"
    ) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: podcast,
            episode: episode,
            guid: "episode-guid",
            action: action,
            timestamp: timestamp,
            position: 42,
            started: 3,
            total: 60,
            device: "device"
        )
    }
}

private enum TestError: Error {
    case writeFailed
    case secretRemovalFailed
    case secretSetFailed
}

private final class FailingWriter: @unchecked Sendable {
    var shouldFail = false
    var shouldFailJournalWrites = false
    var shouldFailSubscriptionJournalWrites = false

    func write(_ data: Data, to url: URL) throws {
        if shouldFail
            || (shouldFailJournalWrites && url.lastPathComponent == "episode-actions.json")
            || (shouldFailSubscriptionJournalWrites && url.lastPathComponent == "subscription-intents.json") {
            throw TestError.writeFailed
        }
        try data.write(to: url, options: .atomic)
    }
}

private final class TestSecrets: GPodderSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    var setErrors: [String: TestError] = [:]
    var removalError: TestError?
    private(set) var removedKeys: [String] = []

    func value(for key: String) throws -> String? {
        values[key]
    }

    func set(_ value: String, for key: String) throws {
        if let error = setErrors.removeValue(forKey: key) {
            throw error
        }
        values[key] = value
    }

    func removeValue(for key: String) throws {
        removedKeys.append(key)
        if let removalError {
            throw removalError
        }
        values.removeValue(forKey: key)
    }
}

// swiftlint:enable file_length
