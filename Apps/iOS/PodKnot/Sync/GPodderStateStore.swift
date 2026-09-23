import Foundation
import PodKnotCore
import Security
// swiftlint:disable file_length

struct GPodderCredentials: Equatable, Sendable {
    var password: String?
    var appToken: String?
}

private enum GPodderSubscriptionOperation: String, Codable, Equatable, Sendable {
    case follow
    case unfollow
}

private struct GPodderSubscriptionIntent: Codable, Equatable, Sendable, Identifiable {
    let eventID: String
    let generation: Int
    let podcast: String
    let operation: GPodderSubscriptionOperation

    var id: String { eventID }
}

private struct GPodderPendingEpisodeAction: Codable, Equatable, Sendable, Identifiable {
    let eventID: String
    let generation: Int
    let action: GPodderEpisodeAction

    var id: String { eventID }
}

private struct GPodderRemoteInbox: Codable, Equatable, Sendable {
    var subscriptions: GPodderSubscriptionPullResult?
    var episodeActions: GPodderEpisodeActionPullResult?
}

private struct GPodderDurableState: Codable, Equatable, Sendable {
    var subscriptionCursor = 0
    var actionCursor = 0
    var lastSuccessfulSync: Date?
    var nextGeneration = 0
    var pendingSubscriptionIntents: [GPodderSubscriptionIntent] = []
    var pendingEpisodeActions: [GPodderPendingEpisodeAction] = []
    var remoteInbox: GPodderRemoteInbox?
}

struct GPodderLegacyImportSnapshot: Sendable {
    let serverURL: URL
    let username: String
    let deviceID: String
    let subscriptionCursor: Int
    let actionCursor: Int
    let replaySubscriptions: Bool
    let replayActions: Bool
    let lastSuccessfulSync: Date?
    let subscriptionURLs: [String]
    let episodeActions: [GPodderEpisodeAction]
}

private struct GPodderStagedEpisodeAction: Codable, Sendable {
    let eventID: String
    let journalGeneration: Int?
    let action: GPodderEpisodeAction
}
private struct GPodderStagedSubscriptionIntent: Codable, Equatable, Sendable {
    let eventID: String
    let journalGeneration: Int?
    let podcast: String
    let operation: GPodderSubscriptionOperation
}
private func quarantineMalformedJSON(at fileURL: URL) {
    try? FileManager.default.moveItem(
        at: fileURL,
        to: fileURL.appendingPathExtension("corrupt-\(UUID().uuidString)")
    )
}

private func decodeLegacyRecords<Record: Decodable>(
    _ type: Record.Type,
    at fileURL: URL
) throws -> [Record] {
    guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
    do {
        return try JSONDecoder().decode([Record].self, from: Data(contentsOf: fileURL))
    } catch {
        quarantineMalformedJSON(at: fileURL)
        throw error
    }
}

enum GPodderStateStoreError: Error, Equatable {
    case keychain(OSStatus)
    case credentialRollbackFailed
}

protocol GPodderSecretStoring: Sendable {
    func value(for key: String) throws -> String?
    func set(_ value: String, for key: String) throws
    func removeValue(for key: String) throws
}

final class GPodderKeychain: GPodderSecretStoring, @unchecked Sendable {
    private let service: String

    init(service: String = "xyz.kuvshynov.PodKnot.gpodder") {
        self.service = service
    }

    func value(for key: String) throws -> String? {
        var query = itemQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw GPodderStateStoreError.keychain(status)
        }
        return String(data: data, encoding: .utf8)
    }

    func set(_ value: String, for key: String) throws {
        let data = Data(value.utf8)
        let query = itemQuery(for: key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw GPodderStateStoreError.keychain(addStatus)
            }
        } else if status != errSecSuccess {
            throw GPodderStateStoreError.keychain(status)
        }
    }

    func removeValue(for key: String) throws {
        let status = SecItemDelete(itemQuery(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GPodderStateStoreError.keychain(status)
        }
    }

    private func itemQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

actor GPodderStateStore {
    private enum Key {
        static let serverURL = "gpodder.serverURL"
        static let username = "gpodder.username"
        static let deviceID = "gpodder.deviceID"
        static let password = "password"
        static let appToken = "appToken"
        static let actionImportVersion = "gpodder.actionImportVersion"
        static let disconnectCleanupPendingSteps = "gpodder.disconnectCleanupPendingSteps"
        static let legacyDisconnectCleanupRequired = "gpodder.disconnectCleanupRequired"
        static let journalGeneration = "gpodder.journalGeneration"
        static let disconnectJournalGeneration = "gpodder.disconnectJournalGeneration"
    }

    private let defaults: UserDefaults
    private let secrets: any GPodderSecretStoring
    private let directory: URL
    private let decoder: JSONDecoder
    private var credentialRevision = UUID()


    init(
        defaultsSuiteName: String? = nil,
        secrets: any GPodderSecretStoring = GPodderKeychain(),
        directory: URL? = nil
    ) {
        let directory = directory ?? Self.defaultDirectory()
        defaults = defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.secrets = secrets
        self.directory = directory
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = decoder
    }

    static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GPodder", isDirectory: true)
    }

    func candidateDeviceID() -> String {
        if let deviceID = defaults.string(forKey: Key.deviceID) {
            return deviceID
        }
        let deviceID = UUID().uuidString.lowercased()
        defaults.set(deviceID, forKey: Key.deviceID)
        return deviceID
    }
    func credentials() throws -> GPodderCredentials {
        GPodderCredentials(
            password: try secrets.value(for: Key.password),
            appToken: try secrets.value(for: Key.appToken)
        )
    }

    @discardableResult
    func saveCredentials(password: String?, appToken: String?) throws -> UUID {
        let previousPassword = try secrets.value(for: Key.password)
        let previousAppToken = try secrets.value(for: Key.appToken)
        do {
            try setSecret(password, for: Key.password)
            try setSecret(appToken, for: Key.appToken)
        } catch {
            let caughtError = error
            var rollbackFailed = false
            do {
                try setSecret(previousPassword, for: Key.password)
            } catch {
                rollbackFailed = true
            }
            do {
                try setSecret(previousAppToken, for: Key.appToken)
            } catch {
                rollbackFailed = true
            }
            if rollbackFailed {
                credentialRevision = UUID()
                throw GPodderStateStoreError.credentialRollbackFailed
            }
            throw caughtError
        }
        credentialRevision = UUID()
        return credentialRevision
    }

    func restoreCredentials(_ credentials: GPodderCredentials, ifRevision revision: UUID) throws {
        guard credentialRevision == revision else { return }
        try saveCredentials(password: credentials.password, appToken: credentials.appToken)
    }
    func hasCredentialRevision(_ revision: UUID) -> Bool {
        credentialRevision == revision
    }

    func removeCredentials() throws {
        try saveCredentials(password: nil, appToken: nil)
    }

    func legacyImportSnapshot() throws -> GPodderLegacyImportSnapshot? {
        guard let serverURLString = defaults.string(forKey: Key.serverURL),
              let serverURL = URL(string: serverURLString),
              let username = defaults.string(forKey: Key.username),
              let deviceID = defaults.string(forKey: Key.deviceID)
        else {
            return nil
        }
        let state = try loadLegacyState()
        let stagedSubscriptions = try decodeLegacyRecords(
            GPodderStagedSubscriptionIntent.self,
            at: legacySubscriptionJournalURL
        )
        let stagedActions = try decodeLegacyRecords(
            GPodderStagedEpisodeAction.self,
            at: legacyEpisodeJournalURL
        ).map(\.action)
        let subscriptionURLs = Set(
            state.pendingSubscriptionIntents.map(\.podcast) + stagedSubscriptions.map(\.podcast)
        ).sorted()
        return GPodderLegacyImportSnapshot(
            serverURL: serverURL,
            username: username,
            deviceID: deviceID,
            subscriptionCursor: state.remoteInbox?.subscriptions == nil ? state.subscriptionCursor : 0,
            actionCursor: state.remoteInbox?.episodeActions == nil ? state.actionCursor : 0,
            replaySubscriptions: state.remoteInbox?.subscriptions != nil,
            replayActions: state.remoteInbox?.episodeActions != nil,
            lastSuccessfulSync: state.lastSuccessfulSync,
            subscriptionURLs: subscriptionURLs,
            episodeActions: GPodderReconciler.latestServerActions(
                state.pendingEpisodeActions.map(\.action) + stagedActions
            )
        )
    }

    func removeLegacyPersistence() throws {
        for url in legacyFileURLs {
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
            }
        }
        for key in [
            Key.serverURL,
            Key.username,
            Key.deviceID,
            Key.actionImportVersion,
            Key.disconnectCleanupPendingSteps,
            Key.legacyDisconnectCleanupRequired,
            Key.journalGeneration,
            Key.disconnectJournalGeneration
        ] {
            defaults.removeObject(forKey: key)
        }
    }

    private var legacyStateFileURL: URL {
        directory.appendingPathComponent("state.json")
    }

    private var legacySubscriptionJournalURL: URL {
        directory.appendingPathComponent("subscription-intents.json")
    }

    private var legacyEpisodeJournalURL: URL {
        directory.appendingPathComponent("episode-actions.json")
    }

    private var legacyFileURLs: [URL] {
        [
            legacyStateFileURL,
            legacySubscriptionJournalURL,
            legacyEpisodeJournalURL
        ]
    }

    private func loadLegacyState() throws -> GPodderDurableState {
        guard FileManager.default.fileExists(atPath: legacyStateFileURL.path) else {
            return GPodderDurableState()
        }
        do {
            return try decoder.decode(GPodderDurableState.self, from: Data(contentsOf: legacyStateFileURL))
        } catch {
            quarantineMalformedJSON(at: legacyStateFileURL)
            throw error
        }
    }

    private func setSecret(_ value: String?, for key: String) throws {
        if let value {
            try secrets.set(value, for: key)
        } else {
            try secrets.removeValue(for: key)
        }
    }
}
// swiftlint:enable file_length
