import Foundation
import XCTest
@testable import PodKnot

final class GPodderStateStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var directory: URL!
    private var secrets: TestSecrets!

    override func setUpWithError() throws {
        suiteName = "GPodderStateStoreTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        secrets = TestSecrets()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testStagedCredentialIsImmutableScopedAndValidatesCommittedIdentity() async throws {
        let generation = UUID()
        let configuration = makeConfiguration()
        let store = makeStore()
        let key = try await store.stageCredential(
            generation: generation, configuration: configuration, secret: "original"
        )
        XCTAssertEqual(key, "account.\(generation.uuidString.lowercased()).secret")
        let repeatedKey = try await makeStore().stageCredential(
            generation: generation, configuration: configuration, secret: "original"
        )
        XCTAssertEqual(repeatedKey, key)
        let account = makeAccount(generation: generation, credentialKey: key)
        let restored = try await makeStore().credential(for: account)
        XCTAssertEqual(restored, "original")
        do {
            _ = try await store.stageCredential(
                generation: generation, configuration: configuration, secret: "replacement"
            )
            XCTFail("A staged generation cannot be overwritten")
        } catch GPodderStateStoreError.conflictingCredential {}
        let stillCommitted = try await store.credential(for: account)
        XCTAssertEqual(stillCommitted, "original")
        let otherAccount = makeAccount(generation: UUID(), credentialKey: key)
        do {
            _ = try await store.credential(for: otherAccount)
            XCTFail("A scoped credential cannot be loaded for another generation")
        } catch GPodderStateStoreError.invalidCredentialIdentity {}
        XCTAssertFalse(defaults.dictionaryRepresentation().values.contains { ($0 as? String) == "original" })
    }

    func testRejectsMismatchedAndMalformedScopedEnvelope() async throws {
        let store = makeStore()
        let generation = UUID()
        let key = try await store.stageCredential(
            generation: generation, configuration: makeConfiguration(), secret: "secret"
        )
        let account = makeAccount(generation: generation, credentialKey: key)
        let raw = try XCTUnwrap(try secrets.value(for: key))
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        envelope["username"] = "other"
        let forged = try String(decoding: JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
        try secrets.set(forged, for: key)
        do {
            _ = try await makeStore().credential(for: account)
            XCTFail("Embedded identity must be checked, not just the key")
        } catch GPodderStateStoreError.invalidCredentialIdentity {}
        try secrets.set("not JSON", for: key)
        do {
            _ = try await store.credential(for: account)
            XCTFail("Malformed keychain data must not look like a missing password")
        } catch GPodderStateStoreError.malformedCredential {}
    }

    func testStagingFailuresLeaveCommittedCredentialUntouched() async throws {
        let store = makeStore()
        let original = makeAccount(generation: UUID())
        let originalKey = try await store.stageCredential(
            generation: original.generation, configuration: makeConfiguration(), secret: "old"
        )
        let committed = makeAccount(generation: original.generation, credentialKey: originalKey)
        let candidate = UUID()
        let candidateKey = "account.\(candidate.uuidString.lowercased()).secret"
        secrets.setErrors[candidateKey] = .setFailed
        do {
            _ = try await store.stageCredential(
                generation: candidate, configuration: makeConfiguration(), secret: "new"
            )
            XCTFail("Expected staging failure")
        } catch TestError.setFailed {}
        let originalAfterFailure = try await makeStore().credential(for: committed)
        XCTAssertEqual(originalAfterFailure, "old")
        XCTAssertNil(try secrets.value(for: candidateKey))
        let staged = try await store.stageCredential(
            generation: candidate, configuration: makeConfiguration(), secret: "new"
        )
        try await makeStore().removeCredential(for: staged)
        let originalAfterRemoval = try await store.credential(for: committed)
        XCTAssertEqual(originalAfterRemoval, "old")
    }

    func testInterruptedReplacementAndCleanupRecoverAcrossStoreReopen() async throws {
        let store = makeStore()
        let first = UUID()
        let oldKey = try await store.stageCredential(
            generation: first, configuration: makeConfiguration(), secret: "old"
        )
        let committedOld = makeAccount(generation: first, credentialKey: oldKey)
        let second = UUID()
        let newKey = try await store.stageCredential(
            generation: second, configuration: makeConfiguration(), secret: "new"
        )
        let beforeCommit = try await makeStore().credential(for: committedOld)
        XCTAssertEqual(beforeCommit, "old")
        try await makeStore().cleanupCredentials(keeping: oldKey)
        XCTAssertNil(try secrets.value(for: newKey))
        let restaged = try await store.stageCredential(
            generation: second, configuration: makeConfiguration(), secret: "new"
        )
        let committedNew = makeAccount(generation: second, credentialKey: restaged)
        let afterCommit = try await makeStore().credential(for: committedNew)
        XCTAssertEqual(afterCommit, "new")
        try await makeStore().cleanupCredentials(keeping: restaged)
        XCTAssertNil(try secrets.value(for: oldKey))
        let afterCleanup = try await store.credential(for: committedNew)
        XCTAssertEqual(afterCleanup, "new")
        try await store.cleanupCredentials(keeping: nil)
        XCTAssertTrue(try secrets.keys(withPrefix: "account.").isEmpty)
    }

    func testLegacySnapshotReadsDefaultsStateAndBothJournals() async throws {
        seedLegacyDefaults()
        let pendingAction = action(timestamp: 10, guid: "one")
        let journalAction = action(timestamp: 12, guid: "two")
        var state = LegacyDurableState(
            subscriptionCursor: 18,
            actionCursor: 19,
            lastSuccessfulSync: Date(timeIntervalSince1970: 20)
        )
        state.pendingSubscriptionIntents = [
            LegacySubscriptionIntent(
                eventID: "pending-subscription",
                generation: 1,
                podcast: "https://example.com/feed.xml",
                operation: .follow
            )
        ]
        state.pendingEpisodeActions = [
            LegacyPendingEpisodeAction(eventID: "pending-action", generation: 2, action: pendingAction)
        ]
        try writeLegacyState(state)
        try JSONEncoder().encode([
            LegacyStagedSubscriptionIntent(
                eventID: "journal-subscription",
                journalGeneration: 1,
                podcast: "https://example.com/other.xml",
                operation: .unfollow
            )
        ]).write(to: directory.appendingPathComponent("subscription-intents.json"))
        try JSONEncoder().encode([
            LegacyEpisodeJournalEntry(
                eventID: "journal-reset", journalGeneration: 1,
                action: GPodderEpisodeAction(
                    podcast: pendingAction.podcast,
                    episode: pendingAction.episode,
                    guid: pendingAction.guid,
                    action: "new",
                    timestamp: 11,
                    position: 0,
                    total: nil
                )
            ),
            LegacyEpisodeJournalEntry(eventID: "journal-action", journalGeneration: 1, action: journalAction)
        ]).write(to: directory.appendingPathComponent("episode-actions.json"))

        let imported = try await makeStore().legacyImportSnapshot()
        let snapshot = try XCTUnwrap(imported)

        XCTAssertEqual(snapshot.serverURL, URL(string: "https://sync.example.com")!)
        XCTAssertEqual(snapshot.username, "user")
        XCTAssertEqual(snapshot.deviceID, "phone")
        XCTAssertEqual(snapshot.subscriptionCursor, 18)
        XCTAssertEqual(snapshot.actionCursor, 19)
        XCTAssertEqual(snapshot.lastSuccessfulSync, Date(timeIntervalSince1970: 20))
        XCTAssertEqual(
            snapshot.subscriptionURLs,
            ["https://example.com/feed.xml", "https://example.com/other.xml"]
        )
        XCTAssertEqual(Set(snapshot.episodeActions.map(\.guid)), Set(["one", "two"]))
        XCTAssertEqual(snapshot.episodeActions.map(\.action), ["play", "new", "play"])
        XCTAssertEqual(snapshot.episodeActions.filter { $0.guid == "one" }.map(\.position), [12, 0])
    }

    @MainActor
    func testRemoteInboxResetsImportedCursorsForServerReplay() async throws {
        seedLegacyDefaults()
        var state = LegacyDurableState()
        state.subscriptionCursor = 18
        state.actionCursor = 27
        state.remoteInbox = LegacyRemoteInbox(
            subscriptions: GPodderSubscriptionPullResult(
                add: ["https://example.com/feed.xml"],
                remove: [],
                timestamp: 19
            ),
            episodeActions: GPodderEpisodeActionPullResult(
                actions: [action(timestamp: 28, guid: "one")],
                serverTimestamp: 29
            )
        )
        try writeLegacyState(state)
        let legacyStore = makeStore()
        let imported = try await legacyStore.legacyImportSnapshot()
        let importSnapshot = try XCTUnwrap(imported)
        XCTAssertTrue(importSnapshot.replaySubscriptions)
        XCTAssertTrue(importSnapshot.replayActions)
        XCTAssertEqual(importSnapshot.subscriptionCursor, 0)
        XCTAssertEqual(importSnapshot.actionCursor, 0)

        let library = try await LibraryStore.open(inMemory: true)
        try await library.importLegacySyncState(from: legacyStore)
        let storedAccount = try await library.syncAccount()
        let account = try XCTUnwrap(storedAccount)
        XCTAssertEqual(account.subscriptionCursor, 0)
        XCTAssertEqual(account.actionCursor, 0)
        XCTAssertNil(account.subscriptionLastPulledAt)
        XCTAssertNil(account.actionLastPulledAt)
        XCTAssertNil(account.lastFullActionPull)

        let migratedAgain = try await legacyStore.legacyImportSnapshot()
        XCTAssertNil(migratedAgain)
    }
    func testLegacyMigrationCopiesBeforePointerCommitAndCleansGlobalsOnlyAfterCommit() async throws {
        try secrets.set("legacy-password", for: "password")
        try secrets.set("legacy-token", for: "appToken")
        let account = makeAccount(generation: UUID())
        let staged = try await makeStore().migrateLegacyCredential(for: account)
        let key = try XCTUnwrap(staged)
        let reopenedKey = try await makeStore().migrateLegacyCredential(for: account)
        XCTAssertEqual(reopenedKey, key)
        XCTAssertEqual(try secrets.value(for: "appToken"), "legacy-token")
        let committed = makeAccount(generation: account.generation, credentialKey: key)
        try await makeStore().finishCredentialMigration(for: committed)
        XCTAssertNil(try secrets.value(for: "password"))
        XCTAssertNil(try secrets.value(for: "appToken"))
        let migratedSecret = try await makeStore().credential(for: committed)
        XCTAssertEqual(migratedSecret, "legacy-token")
        let recoveredKey = try await makeStore().migrateLegacyCredential(for: committed)
        XCTAssertEqual(recoveredKey, key)
    }

    func testInterruptedLegacyGlobalDeletionRetriesAfterReopen() async throws {
        try secrets.set("legacy-token", for: "appToken")
        let account = makeAccount(generation: UUID())
        let staged = try await makeStore().migrateLegacyCredential(for: account)
        let committed = makeAccount(generation: account.generation, credentialKey: try XCTUnwrap(staged))
        secrets.removeErrors["appToken"] = .setFailed
        do {
            try await makeStore().finishCredentialMigration(for: committed)
            XCTFail("Simulated interruption before global deletion")
        } catch TestError.setFailed {}
        XCTAssertEqual(try secrets.value(for: "appToken"), "legacy-token")
        let restored = try await makeStore().credential(for: committed)
        XCTAssertEqual(restored, "legacy-token")
        try await makeStore().finishCredentialMigration(for: committed)
        XCTAssertNil(try secrets.value(for: "appToken"))
    }

    func testLockedKeychainDoesNotDeleteAccountOrOrphanCredentials() async throws {
        let store = makeStore()
        let generation = UUID()
        let key = try await store.stageCredential(
            generation: generation, configuration: makeConfiguration(), secret: "secret"
        )
        let account = makeAccount(generation: generation, credentialKey: key)
        secrets.readError = .locked
        do {
            _ = try await makeStore().credential(for: account)
            XCTFail("Protected-data lock must not appear as a missing credential")
        } catch TestError.locked {}
        secrets.readError = nil
        secrets.listError = .locked
        do {
            try await makeStore().cleanupCredentials(keeping: nil)
            XCTFail("Locked enumeration must defer cleanup")
        } catch TestError.locked {}
        secrets.listError = nil
        let recoveredSecret = try await makeStore().credential(for: account)
        XCTAssertEqual(recoveredSecret, "secret")
    }

    func testMalformedLegacyJSONIsQuarantinedAndSubsequentReadsRecover() async throws {
        seedLegacyDefaults()
        let malformed = Data("not json".utf8)
        try malformed.write(to: directory.appendingPathComponent("state.json"))
        try malformed.write(to: directory.appendingPathComponent("subscription-intents.json"))
        try malformed.write(to: directory.appendingPathComponent("episode-actions.json"))
        let store = makeStore()

        for expectedFailure in ["state", "subscription journal", "episode journal"] {
            do {
                _ = try await store.legacyImportSnapshot()
                XCTFail("Expected malformed \(expectedFailure) failure")
            } catch {
            }
        }

        let imported = try await store.legacyImportSnapshot()
        let recovered = try XCTUnwrap(imported)
        XCTAssertEqual(recovered.subscriptionCursor, 0)
        let artifacts = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".corrupt-") }
        XCTAssertEqual(artifacts.count, 3)
        for artifact in artifacts {
            XCTAssertEqual(try Data(contentsOf: artifact), malformed)
        }
    }

    func testLegacyCleanupRemovesFilesAndDefaultsButNotCredentials() async throws {
        seedLegacyDefaults()
        try writeLegacyState(LegacyDurableState())
        try Data("[]".utf8).write(to: directory.appendingPathComponent("subscription-intents.json"))
        try Data("[]".utf8).write(to: directory.appendingPathComponent("episode-actions.json"))
        let store = makeStore()
        try secrets.set("password-secret", for: "password")
        try secrets.set("token-secret", for: "appToken")

        try await store.removeLegacyPersistence()
        try await store.removeLegacyPersistence()

        XCTAssertNil(defaults.string(forKey: "gpodder.serverURL"))
        XCTAssertNil(defaults.string(forKey: "gpodder.username"))
        XCTAssertNil(defaults.string(forKey: "gpodder.deviceID"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("state.json").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("subscription-intents.json").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("episode-actions.json").path
        ))
        let credentials = try await store.credentials()
        XCTAssertEqual(
            credentials,
            GPodderCredentials(password: "password-secret", appToken: "token-secret")
        )
    }

    private func makeConfiguration() -> GPodderConfiguration {
        GPodderConfiguration(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "user",
            deviceID: "phone"
        )
    }

    private func makeAccount(generation: UUID, credentialKey: String? = nil) -> SyncAccountSnapshot {
        SyncAccountSnapshot(
            generation: generation,
            serverURL: makeConfiguration().serverURL,
            username: "user",
            deviceID: "phone",
            subscriptionCursor: 0,
            actionCursor: 0,
            subscriptionLastPulledAt: nil,
            actionLastPulledAt: nil,
            lastFullActionPull: nil,
            lastSuccessfulSync: nil,
            credentialKey: credentialKey,
            serverKindRaw: nil,
            actionCursorSupported: nil,
            baselineComplete: false,
            needsFullRepair: false,
            nextExchangeDomainRaw: "subscriptions"
        )
    }

    private func makeStore() -> GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory)
    }

    private func seedLegacyDefaults() {
        defaults.set("https://sync.example.com", forKey: "gpodder.serverURL")
        defaults.set("user", forKey: "gpodder.username")
        defaults.set("phone", forKey: "gpodder.deviceID")
    }

    private func writeLegacyState(_ state: LegacyDurableState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(state).write(to: directory.appendingPathComponent("state.json"))
    }

    private func action(timestamp: Int, guid: String) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: "https://example.com/feed.xml",
            episode: "https://example.com/\(guid).mp3",
            guid: guid,
            action: "play",
            timestamp: timestamp,
            position: 12,
            total: 60
        )
    }
}

private enum LegacySubscriptionOperation: String, Codable {
    case follow
    case unfollow
}

private struct LegacySubscriptionIntent: Codable {
    let eventID: String
    let generation: Int
    let podcast: String
    let operation: LegacySubscriptionOperation
}

private struct LegacyPendingEpisodeAction: Codable {
    let eventID: String
    let generation: Int
    let action: GPodderEpisodeAction
}

private struct LegacyDurableState: Codable {
    var subscriptionCursor = 0
    var actionCursor = 0
    var lastSuccessfulSync: Date?
    var nextGeneration = 0
    var pendingSubscriptionIntents: [LegacySubscriptionIntent] = []
    var pendingEpisodeActions: [LegacyPendingEpisodeAction] = []
    var remoteInbox: LegacyRemoteInbox?
}

private struct LegacyRemoteInbox: Codable {
    let subscriptions: GPodderSubscriptionPullResult?
    let episodeActions: GPodderEpisodeActionPullResult?
}

private struct LegacyStagedSubscriptionIntent: Codable {
    let eventID: String
    let journalGeneration: Int?
    let podcast: String
    let operation: LegacySubscriptionOperation
}

private struct LegacyEpisodeJournalEntry: Codable {
    let eventID: String
    let journalGeneration: Int?
    let action: GPodderEpisodeAction
}

private enum TestError: Error {
    case setFailed
    case locked
}

private final class TestSecrets: GPodderSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    var setErrors: [String: TestError] = [:]
    var removeErrors: [String: TestError] = [:]
    var readError: TestError?
    var listError: TestError?

    func value(for key: String) throws -> String? {
        if let readError { throw readError }
        return values[key]
    }

    func set(_ value: String, for key: String) throws {
        if let error = setErrors.removeValue(forKey: key) {
            throw error
        }
        values[key] = value
    }

    func removeValue(for key: String) throws {
        if let error = removeErrors.removeValue(forKey: key) {
            throw error
        }
        values.removeValue(forKey: key)
    }

    func keys(withPrefix prefix: String) throws -> [String] {
        if let listError { throw listError }
        return values.keys.filter { $0.hasPrefix(prefix) }.sorted()
    }
}
