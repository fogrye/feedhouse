import Foundation
import FeedHouseCore
import Security
// swiftlint:disable file_length

struct GPodderCredentials: Equatable, Sendable {
    var password: String?
    var appToken: String?
}

/// Pre-account sync files, read once for import. Only the fields the import uses are decoded.
private struct GPodderLegacySubscription: Decodable {
    let podcast: String
}

private struct GPodderLegacyEpisodeAction: Decodable {
    let action: GPodderEpisodeAction
}

private struct GPodderRemoteInbox: Decodable {
    var subscriptions: GPodderSubscriptionPullResult?
    var episodeActions: GPodderEpisodeActionPullResult?
}

private struct GPodderDurableState: Decodable {
    var subscriptionCursor = 0
    var actionCursor = 0
    var lastSuccessfulSync: Date?
    var pendingSubscriptionIntents: [GPodderLegacySubscription] = []
    var pendingEpisodeActions: [GPodderLegacyEpisodeAction] = []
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
    case invalidCredentialIdentity
    case missingCredential
    case conflictingCredential
    case malformedCredential
}

protocol GPodderSecretStoring: Sendable {
    func value(for key: String) throws -> String?
    /// `thisDeviceOnly` keeps the value out of backups that restore onto another device.
    func set(_ value: String, for key: String, thisDeviceOnly: Bool) throws
    func removeValue(for key: String) throws
    func keys(withPrefix prefix: String) throws -> [String]
}

extension GPodderSecretStoring {
    func set(_ value: String, for key: String) throws {
        try set(value, for: key, thisDeviceOnly: false)
    }
}

final class GPodderKeychain: GPodderSecretStoring, @unchecked Sendable {
    private let service: String

    init(service: String = "xyz.kuvshynov.FeedHouse.gpodder") {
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
        guard let value = String(data: data, encoding: .utf8) else {
            throw GPodderStateStoreError.malformedCredential
        }
        return value
    }

    func set(_ value: String, for key: String, thisDeviceOnly: Bool) throws {
        let data = Data(value.utf8)
        let query = itemQuery(for: key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: thisDeviceOnly
                ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                : kSecAttrAccessibleAfterFirstUnlock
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

    func keys(withPrefix prefix: String) throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            throw GPodderStateStoreError.keychain(status)
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
            .filter { $0.hasPrefix(prefix) }
    }

    private func itemQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

/// A FeedHouse proxy's identity and the sync bookkeeping kept for it, for one account generation.
struct GPodderProxyState: Codable, Equatable, Sendable {
    var generation: String
    var info: FeedHouseServerInfo?
    /// The `timestamp` of the last applied updates response.
    var updatesCursor: Int?
    var updatesFailureCount = 0
    var updatesRetryAt: Date?
    /// Digest of the Up Next list last posted to the proxy.
    var postedDigest: String?
}

/// Where this phone is in the FeedHouse web player's Up Next edits, for one account generation.
struct ProxyQueueState: Codable, Equatable, Sendable {
    var generation: String
    var epoch: String?
    /// The newest op replayed here, within `epoch`.
    var applied = 0
    /// Digest of the last snapshot the server took, with the `applied` it carried.
    var postedDigest: String?
}

actor GPodderStateStore {
    private enum Key {
        static let serverURL = "gpodder.serverURL"
        static let username = "gpodder.username"
        static let deviceID = "gpodder.deviceID"
        /// Keychain key of this phone's server device ID; outside `account.` so credential cleanup keeps it.
        static let secretDeviceID = "device.id"
        static let password = "password"
        static let appToken = "appToken"
        static let actionImportVersion = "gpodder.actionImportVersion"
        static let disconnectCleanupPendingSteps = "gpodder.disconnectCleanupPendingSteps"
        static let legacyDisconnectCleanupRequired = "gpodder.disconnectCleanupRequired"
        static let journalGeneration = "gpodder.journalGeneration"
        static let disconnectJournalGeneration = "gpodder.disconnectJournalGeneration"
        static let proxyState = "gpodder.proxyState"
        static let queueState = "gpodder.queueState"
    }

    private let defaults: UserDefaults
    private let secrets: any GPodderSecretStoring
    private let directory: URL
    private let decoder: JSONDecoder
    private static let credentialPrefix = "account."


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
        URL.applicationSupportDirectory.appendingPathComponent("GPodder", isDirectory: true)
    }

    /// This phone's server device ID. The Keychain survives a reinstall, so the same server device is reused;
    /// an ID from before the Keychain was used (UserDefaults) is adopted so existing installs keep theirs.
    func candidateDeviceID() throws -> String {
        if let deviceID = try secrets.value(for: Key.secretDeviceID) {
            return deviceID
        }
        let deviceID = defaults.string(forKey: Key.deviceID) ?? UUID().uuidString.lowercased()
        try secrets.set(deviceID, for: Key.secretDeviceID, thisDeviceOnly: true)
        return deviceID
    }

    /// Records the connected account's device ID for later reinstalls. Best effort: a Keychain failure changes nothing.
    func rememberDeviceIDIfMissing(_ deviceID: String) {
        guard (try? secrets.value(for: Key.secretDeviceID)) == nil else { return }
        try? secrets.set(deviceID, for: Key.secretDeviceID, thisDeviceOnly: true)
    }

    /// Legacy global values are read only while importing an existing account.
    func credentials() throws -> GPodderCredentials {
        GPodderCredentials(
            password: try secrets.value(for: Key.password),
            appToken: try secrets.value(for: Key.appToken)
        )
    }

    func stageCredential(
        generation: UUID,
        configuration: GPodderConfiguration,
        secret: String
    ) throws -> String {
        guard let serverURL = Self.normalizedCredentialURL(configuration.serverURL),
              serverURL == configuration.serverURL,
              !configuration.username.isEmpty,
              !secret.isEmpty else {
            throw GPodderStateStoreError.invalidCredentialIdentity
        }
        let key = Self.credentialKey(for: generation)
        let envelope = CredentialEnvelope(
            generation: generation,
            serverURL: serverURL.absoluteString,
            username: configuration.username,
            secret: secret
        )
        if let existing = try secrets.value(for: key) {
            guard try decodeCredential(existing) == envelope else {
                throw GPodderStateStoreError.conflictingCredential
            }
            return key
        }
        let data = try JSONEncoder().encode(envelope)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw GPodderStateStoreError.malformedCredential
        }
        try secrets.set(encoded, for: key)
        return key
    }

    func credential(for account: SyncAccountSnapshot) throws -> String? {
        guard let key = account.credentialKey else { return nil }
        guard key == Self.credentialKey(for: account.generation),
              let serverURL = Self.normalizedCredentialURL(account.serverURL),
              serverURL == account.serverURL else {
            throw GPodderStateStoreError.invalidCredentialIdentity
        }
        guard let raw = try secrets.value(for: key) else {
            throw GPodderStateStoreError.missingCredential
        }
        let envelope = try decodeCredential(raw)
        guard envelope.generation == account.generation,
              envelope.serverURL == serverURL.absoluteString,
              envelope.username == account.username else {
            throw GPodderStateStoreError.invalidCredentialIdentity
        }
        return envelope.secret
    }

    func removeCredential(for key: String) throws {
        guard key.hasPrefix(Self.credentialPrefix), key.hasSuffix(".secret") else {
            throw GPodderStateStoreError.invalidCredentialIdentity
        }
        try secrets.removeValue(for: key)
    }

    /// What this phone knows about a FeedHouse proxy behind the account; the whole record belongs to one account
    /// generation and is ignored (and replaced) under any other.
    func proxyState(for generation: UUID) -> GPodderProxyState {
        if let data = defaults.data(forKey: Key.proxyState),
           let state = try? JSONDecoder().decode(GPodderProxyState.self, from: data),
           state.generation == generation.uuidString {
            return state
        }
        return GPodderProxyState(generation: generation.uuidString)
    }

    func saveProxyState(_ state: GPodderProxyState) {
        guard proxyState(forRaw: state.generation) != state,
              let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Key.proxyState)
    }

    func clearProxyState() {
        defaults.removeObject(forKey: Key.proxyState)
        defaults.removeObject(forKey: Key.queueState)
    }

    /// Kept apart from `proxyState`, which a sync pass reads and writes back whole while Up Next syncs.
    func queueState(for generation: UUID) -> ProxyQueueState {
        if let data = defaults.data(forKey: Key.queueState),
           let state = try? JSONDecoder().decode(ProxyQueueState.self, from: data),
           state.generation == generation.uuidString {
            return state
        }
        return ProxyQueueState(generation: generation.uuidString)
    }

    func saveQueueState(_ state: ProxyQueueState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Key.queueState)
    }

    private func proxyState(forRaw generation: String) -> GPodderProxyState? {
        defaults.data(forKey: Key.proxyState)
            .flatMap { try? JSONDecoder().decode(GPodderProxyState.self, from: $0) }
            .flatMap { $0.generation == generation ? $0 : nil }
    }

    /// Call only after the committed account has been read and no candidate is being staged.
    func cleanupCredentials(keeping key: String?) throws {
        for orphan in try secrets.keys(withPrefix: Self.credentialPrefix) where orphan != key {
            try secrets.removeValue(for: orphan)
        }
        if key == nil {
            try secrets.removeValue(for: Key.password)
            try secrets.removeValue(for: Key.appToken)
        }
    }

    /// Copies the selected legacy secret; the caller must durably commit the returned pointer.
    /// Repeated calls after a crash reuse an identical staged record.
    func migrateLegacyCredential(for account: SyncAccountSnapshot) throws -> String? {
        if let key = account.credentialKey {
            _ = try credential(for: account)
            return key
        }
        let key = Self.credentialKey(for: account.generation)
        if let raw = try secrets.value(for: key) {
            let envelope = try decodeCredential(raw)
            guard envelope.generation == account.generation,
                  envelope.serverURL == account.serverURL.absoluteString,
                  envelope.username == account.username else {
                throw GPodderStateStoreError.invalidCredentialIdentity
            }
            return key
        }
        let legacy = try credentials()
        guard let secret = legacy.appToken ?? legacy.password, !secret.isEmpty else { return nil }
        return try stageCredential(
            generation: account.generation,
            configuration: GPodderConfiguration(
                serverURL: account.serverURL,
                username: account.username,
                deviceID: account.deviceID
            ),
            secret: secret
        )
    }

    /// After pointer commit only: failure leaves global values for retry, never overwrites the scoped record.
    func finishCredentialMigration(for account: SyncAccountSnapshot) throws {
        guard account.credentialKey != nil, try credential(for: account) != nil else {
            throw GPodderStateStoreError.missingCredential
        }
        try secrets.removeValue(for: Key.password)
        try secrets.removeValue(for: Key.appToken)
    }

    private struct CredentialEnvelope: Codable, Equatable {
        let generation: UUID
        let serverURL: String
        let username: String
        let secret: String
    }

    private static func credentialKey(for generation: UUID) -> String {
        "\(credentialPrefix)\(generation.uuidString.lowercased()).secret"
    }

    private static func normalizedCredentialURL(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              let normalized = FeedURLNormalizer.normalize(url) else { return nil }
        if normalized.scheme == "https" { return normalized }
        guard let host = normalized.host?.lowercased(), normalized.scheme == "http",
              GPodderClient.allowsTransport(scheme: "http", host: host) else { return nil }
        return normalized
    }

    private func decodeCredential(_ raw: String) throws -> CredentialEnvelope {
        guard let envelope = try? JSONDecoder().decode(CredentialEnvelope.self, from: Data(raw.utf8)),
              !envelope.secret.isEmpty else {
            throw GPodderStateStoreError.malformedCredential
        }
        return envelope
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
            GPodderLegacySubscription.self,
            at: legacySubscriptionJournalURL
        )
        let stagedActions = try decodeLegacyRecords(
            GPodderLegacyEpisodeAction.self,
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
            episodeActions: state.pendingEpisodeActions.map(\.action) + stagedActions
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

}
// swiftlint:enable file_length
