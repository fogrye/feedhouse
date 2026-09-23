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

    func testCredentialsUseSecretStoreAndRollbackPartialUpdate() async throws {
        let store = makeStore()
        try await store.saveCredentials(password: "password-secret", appToken: "token-secret")
        secrets.setErrors["appToken"] = .setFailed

        do {
            try await store.saveCredentials(password: "replacement", appToken: "bad-token")
            XCTFail("Expected update failure")
        } catch TestError.setFailed {
        }

        let credentials = try await store.credentials()
        XCTAssertEqual(
            credentials,
            GPodderCredentials(password: "password-secret", appToken: "token-secret")
        )
        let defaultsValues = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        XCTAssertFalse(defaultsValues.contains("password-secret"))
        XCTAssertFalse(defaultsValues.contains("token-secret"))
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
    func testCredentialRollbackCannotOverwriteNewerRevision() async throws {
        let store = makeStore()
        try await store.saveCredentials(password: "old", appToken: "old-token")
        let previous = try await store.credentials()
        let staleRevision = try await store.saveCredentials(password: "stale", appToken: nil)
        _ = try await store.saveCredentials(password: "replacement", appToken: nil)
        try await store.restoreCredentials(previous, ifRevision: staleRevision)
        let credentials = try await store.credentials()
        XCTAssertEqual(credentials, GPodderCredentials(password: "replacement", appToken: nil))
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
        try await store.saveCredentials(password: "password-secret", appToken: "token-secret")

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
}

private final class TestSecrets: GPodderSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    var setErrors: [String: TestError] = [:]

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
        values.removeValue(forKey: key)
    }
}
