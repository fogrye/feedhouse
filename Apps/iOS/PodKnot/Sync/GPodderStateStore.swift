import Foundation
import PodKnotCore
import Security
// swiftlint:disable file_length

struct GPodderCredentials: Equatable, Sendable {
    var password: String?
    var appToken: String?
}

enum GPodderSubscriptionOperation: String, Codable, Equatable, Sendable {
    case follow
    case unfollow
}

struct GPodderSubscriptionIntent: Codable, Equatable, Sendable, Identifiable {
    let eventID: String
    let generation: Int
    let podcast: String
    let operation: GPodderSubscriptionOperation

    var id: String { eventID }
}

struct GPodderPendingEpisodeAction: Codable, Equatable, Sendable, Identifiable {
    let eventID: String
    let generation: Int
    let action: GPodderEpisodeAction

    var id: String { eventID }
}

struct GPodderRemoteInbox: Codable, Equatable, Sendable {
    var subscriptions: GPodderSubscriptionPullResult?
    var episodeActions: GPodderEpisodeActionPullResult?
}

struct GPodderDurableState: Codable, Equatable, Sendable {
    var subscriptionCursor = 0
    var actionCursor = 0
    var lastSuccessfulSync: Date?
    var nextGeneration = 0
    var pendingSubscriptionIntents: [GPodderSubscriptionIntent] = []
    var pendingEpisodeActions: [GPodderPendingEpisodeAction] = []
    var remoteInbox: GPodderRemoteInbox?
}

private struct GPodderStagedEpisodeAction: Codable, Sendable {
    let eventID: String
    let journalGeneration: Int?
    let action: GPodderEpisodeAction
}
struct GPodderStagedSubscriptionIntent: Codable, Equatable, Sendable {
    let eventID: String
    let journalGeneration: Int?
    let podcast: String
    let operation: GPodderSubscriptionOperation
}
private func canonicalFeedURL(_ rawURL: String) -> String {
    FeedURLNormalizer.normalize(rawURL)?.absoluteString ?? rawURL
}
private func quarantineMalformedJSON(at fileURL: URL) {
    try? FileManager.default.moveItem(
        at: fileURL,
        to: fileURL.appendingPathExtension("corrupt-\(UUID().uuidString)")
    )
}
private final class GPodderEpisodeActionJournal: @unchecked Sendable {
    private let fileURL: URL
    private let writer: @Sendable (Data, URL) throws -> Void
    private let lock = NSLock()

    init(directory: URL, writer: @escaping @Sendable (Data, URL) throws -> Void) {
        fileURL = directory.appendingPathComponent("episode-actions.json")
        self.writer = writer
    }
    func stage(_ action: GPodderEpisodeAction, journalGeneration: Int) throws {
        lock.lock(); defer { lock.unlock() }
        var staged = try read()
        staged.removeAll { GPodderReconciler.domainIdentity(for: $0.action)
            == GPodderReconciler.domainIdentity(for: action) }
        staged.append(GPodderStagedEpisodeAction(
            eventID: UUID().uuidString, journalGeneration: journalGeneration, action: action
        ))
        try write(staged)
    }

    func snapshot() throws -> [GPodderStagedEpisodeAction] {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        let latest = Self.latest(staged)
        if latest.count != staged.count { try write(latest) }
        return latest
    }

    func remove(eventIDs: Set<String>) throws {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        guard !staged.isEmpty else { return }
        let retained = staged.filter { !eventIDs.contains($0.eventID) }
        try write(retained)
        if retained.isEmpty { try removeFile() }
    }

    func remove(journalGenerationsThrough generation: Int) throws {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        guard !staged.isEmpty else { return }
        let retained = staged.filter { ($0.journalGeneration ?? 0) > generation }
        try write(retained)
        if retained.isEmpty { try removeFile() }
    }

    private func removeFile() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    private func read() throws -> [GPodderStagedEpisodeAction] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode([GPodderStagedEpisodeAction].self, from: data)
        } catch {
            quarantineMalformedJSON(at: fileURL)
            throw error
        }
    }

    private func write(_ staged: [GPodderStagedEpisodeAction]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try writer(JSONEncoder().encode(staged), fileURL)
    }

    private static func latest(_ staged: [GPodderStagedEpisodeAction]) -> [GPodderStagedEpisodeAction] {
        var identities = Set<String>()
        return staged.reversed().filter {
            identities.insert(GPodderReconciler.domainIdentity(for: $0.action)).inserted
        }.reversed()
    }
}
private final class GPodderSubscriptionIntentJournal: @unchecked Sendable {
    private let fileURL: URL
    private let writer: @Sendable (Data, URL) throws -> Void
    private let lock = NSLock()

    init(directory: URL, writer: @escaping @Sendable (Data, URL) throws -> Void) {
        fileURL = directory.appendingPathComponent("subscription-intents.json")
        self.writer = writer
    }
    func stage(
        podcast: String,
        operation: GPodderSubscriptionOperation,
        journalGeneration: Int
    ) throws {
        lock.lock(); defer { lock.unlock() }
        let podcast = canonicalFeedURL(podcast)
        var staged = try read()
        staged.removeAll { canonicalFeedURL($0.podcast) == podcast }
        staged.append(GPodderStagedSubscriptionIntent(
            eventID: UUID().uuidString,
            journalGeneration: journalGeneration,
            podcast: podcast,
            operation: operation
        ))
        try write(staged)
    }

    func snapshot() throws -> [GPodderStagedSubscriptionIntent] {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        let latest = Self.latest(staged)
        if latest != staged { try write(latest) }
        return latest
    }

    func remove(eventIDs: Set<String>) throws {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        guard !staged.isEmpty else { return }
        let retained = staged.filter { !eventIDs.contains($0.eventID) }
        try write(retained)
        if retained.isEmpty { try removeFile() }
    }

    func remove(journalGenerationsThrough generation: Int) throws {
        lock.lock(); defer { lock.unlock() }
        let staged = try read()
        guard !staged.isEmpty else { return }
        let retained = staged.filter { ($0.journalGeneration ?? 0) > generation }
        try write(retained)
        if retained.isEmpty { try removeFile() }
    }

    private func removeFile() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    private func read() throws -> [GPodderStagedSubscriptionIntent] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        do {
            return try JSONDecoder().decode([GPodderStagedSubscriptionIntent].self, from: data)
        } catch {
            quarantineMalformedJSON(at: fileURL)
            throw error
        }
    }

    private func write(_ staged: [GPodderStagedSubscriptionIntent]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try writer(JSONEncoder().encode(staged), fileURL)
    }

    private static func latest(
        _ staged: [GPodderStagedSubscriptionIntent]
    ) -> [GPodderStagedSubscriptionIntent] {
        var podcasts = Set<String>()
        var latest: [GPodderStagedSubscriptionIntent] = []
        for record in staged.reversed() {
            let podcast = canonicalFeedURL(record.podcast)
            guard podcasts.insert(podcast).inserted else { continue }
            latest.append(GPodderStagedSubscriptionIntent(
                eventID: record.eventID,
                journalGeneration: record.journalGeneration,
                podcast: podcast,
                operation: record.operation
            ))
        }
        return Array(latest.reversed())
    }
}

enum GPodderStateStoreError: Error, Equatable {
    case keychain(OSStatus)
    case disconnectCleanupRequired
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

// swiftlint:disable:next type_body_length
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

    private enum DisconnectCleanupStep: String, CaseIterable {
        case configuration
        case stateFile
        case subscriptionJournal
        case episodeJournal
        case password
        case appToken
    }

    private static let currentActionImportVersion = 1

    nonisolated(unsafe) private let defaults: UserDefaults
    private let secrets: any GPodderSecretStoring
    private let directory: URL
    private let writer: @Sendable (Data, URL) throws -> Void
    private nonisolated let episodeActionJournal: GPodderEpisodeActionJournal
    private nonisolated let subscriptionIntentJournal: GPodderSubscriptionIntentJournal
    private nonisolated let journalBoundaryLock = NSLock()
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()

    init(
        defaultsSuiteName: String? = nil,
        secrets: any GPodderSecretStoring = GPodderKeychain(),
        directory: URL? = nil,
        writer: @escaping @Sendable (Data, URL) throws -> Void = { data, url in
            try data.write(to: url, options: .atomic)
        }
    ) {
        let directory = directory ?? Self.defaultDirectory()
        defaults = defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        self.secrets = secrets
        self.directory = directory
        self.writer = writer
        episodeActionJournal = GPodderEpisodeActionJournal(directory: directory, writer: writer)
        subscriptionIntentJournal = GPodderSubscriptionIntentJournal(directory: directory, writer: writer)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let pendingSteps = self.defaults.stringArray(forKey: Key.disconnectCleanupPendingSteps) ?? []
        if self.defaults.object(forKey: Key.disconnectJournalGeneration) == nil,
           self.defaults.bool(forKey: Key.legacyDisconnectCleanupRequired)
            || pendingSteps.contains(where: { DisconnectCleanupStep(rawValue: $0) != nil }) {
            self.defaults.set(
                self.defaults.integer(forKey: Key.journalGeneration),
                forKey: Key.disconnectJournalGeneration
            )
        }
    }
    static func defaultDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GPodder", isDirectory: true)
    }
    var stateFileURL: URL {
        directory.appendingPathComponent("state.json")
    }
    nonisolated func stageSubscriptionIntent(
        podcast: String,
        operation: GPodderSubscriptionOperation
    ) throws {
        journalBoundaryLock.lock(); defer { journalBoundaryLock.unlock() }
        try subscriptionIntentJournal.stage(
            podcast: podcast,
            operation: operation,
            journalGeneration: activeJournalGeneration()
        )
    }
    nonisolated func stagedSubscriptionIntents() throws -> [GPodderStagedSubscriptionIntent] {
        try subscriptionIntentJournal.snapshot()
    }
    nonisolated func stageEpisodeAction(_ action: GPodderEpisodeAction) throws {
        journalBoundaryLock.lock(); defer { journalBoundaryLock.unlock() }
        try episodeActionJournal.stage(
            action,
            journalGeneration: activeJournalGeneration()
        )
    }
    nonisolated func stagedEpisodeActions() throws -> [GPodderEpisodeAction] {
        try episodeActionJournal.snapshot().map(\.action)
    }
    private nonisolated func activeJournalGeneration() -> Int {
        guard defaults.object(forKey: Key.disconnectJournalGeneration) != nil else {
            return defaults.integer(forKey: Key.journalGeneration)
        }
        return defaults.integer(forKey: Key.disconnectJournalGeneration) + 1
    }
    nonisolated func configurationSnapshot() -> GPodderConfiguration? {
        guard !hasPendingDisconnectCleanup(),
              let serverURLString = defaults.string(forKey: Key.serverURL),
              let serverURL = URL(string: serverURLString),
              let username = defaults.string(forKey: Key.username)
        else {
            return nil
        }
        return GPodderConfiguration(serverURL: serverURL, username: username, deviceID: persistedDeviceID())
    }
    nonisolated func deviceIDSnapshot() -> String {
        persistedDeviceID()
    }
    func deviceID() -> String {
        deviceIDSnapshot()
    }
    func configuration() -> GPodderConfiguration? {
        configurationSnapshot()
    }
    private nonisolated func persistedDeviceID() -> String {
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
    func saveConfiguration(
        serverURL: URL,
        username: String,
        password: String?,
        appToken: String?
    ) throws -> GPodderConfiguration {
        guard !needsDisconnectCleanup() else {
            throw GPodderStateStoreError.disconnectCleanupRequired
        }
        let previousPassword = try secrets.value(for: Key.password)
        let previousAppToken = try secrets.value(for: Key.appToken)
        do {
            try setSecret(password, for: Key.password)
            try setSecret(appToken, for: Key.appToken)
        } catch {
            let caughtError = error
            try? setSecret(previousPassword, for: Key.password)
            try? setSecret(previousAppToken, for: Key.appToken)
            throw caughtError
        }
        let configuration = GPodderConfiguration(
            serverURL: serverURL, username: username, deviceID: deviceIDSnapshot()
        )
        defaults.set(serverURL.absoluteString, forKey: Key.serverURL)
        defaults.set(username, forKey: Key.username)
        return configuration
    }
    func loadState() throws -> GPodderDurableState {
        guard FileManager.default.fileExists(atPath: stateFileURL.path) else {
            return GPodderDurableState()
        }
        let data = try Data(contentsOf: stateFileURL)
        do {
            return try decoder.decode(GPodderDurableState.self, from: data)
        } catch {
            quarantineMalformedJSON(at: stateFileURL)
            throw error
        }
    }
    func replaceState(with state: GPodderDurableState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try writer(encoder.encode(state), stateFileURL)
    }
    @discardableResult
    func updateState(
        _ mutation: @Sendable (inout GPodderDurableState) -> Void
    ) throws -> GPodderDurableState {
        var state = try loadState()
        mutation(&state)
        try replaceState(with: state)
        return state
    }
    func needsActionImport() -> Bool {
        defaults.integer(forKey: Key.actionImportVersion) < Self.currentActionImportVersion
    }
    func markActionImportCurrent() {
        defaults.set(Self.currentActionImportVersion, forKey: Key.actionImportVersion)
    }
    func enqueueSubscriptionIntent(
        podcast: String,
        operation: GPodderSubscriptionOperation
    ) throws -> GPodderSubscriptionIntent {
        var state = try loadState()
        let podcast = canonicalFeedURL(podcast)
        state.nextGeneration += 1
        let intent = GPodderSubscriptionIntent(
            eventID: UUID().uuidString,
            generation: state.nextGeneration,
            podcast: podcast,
            operation: operation
        )
        state.pendingSubscriptionIntents.removeAll {
            canonicalFeedURL($0.podcast) == podcast
        }
        state.pendingSubscriptionIntents.append(intent)
        try replaceState(with: state)
        return intent
    }
    @discardableResult
    func enqueueEpisodeAction(_ action: GPodderEpisodeAction) throws -> GPodderPendingEpisodeAction {
        var state = try loadState()
        state.nextGeneration += 1
        let pending = GPodderPendingEpisodeAction(
            eventID: UUID().uuidString,
            generation: state.nextGeneration,
            action: action
        )
        state.pendingEpisodeActions.removeAll {
            GPodderReconciler.domainIdentity(for: $0.action) == GPodderReconciler.domainIdentity(for: action)
        }
        state.pendingEpisodeActions.append(pending)
        try replaceState(with: state)
        return pending
    }

    func absorbStagedSubscriptionIntents() throws {
        let staged = try subscriptionIntentJournal.snapshot()
        guard !staged.isEmpty else { return }
        var state = try loadState()
        for record in staged {
            guard !state.pendingSubscriptionIntents.contains(where: { $0.eventID == record.eventID })
            else { continue }
            let podcast = canonicalFeedURL(record.podcast)
            state.nextGeneration += 1
            state.pendingSubscriptionIntents.removeAll {
                canonicalFeedURL($0.podcast) == podcast
            }
            state.pendingSubscriptionIntents.append(GPodderSubscriptionIntent(
                eventID: record.eventID,
                generation: state.nextGeneration,
                podcast: podcast,
                operation: record.operation
            ))
        }
        try replaceState(with: state)
        try subscriptionIntentJournal.remove(eventIDs: Set(staged.map(\.eventID)))
    }

    func absorbStagedEpisodeActions() throws {
        let staged = try episodeActionJournal.snapshot()
        guard !staged.isEmpty else { return }
        var state = try loadState()
        for record in staged {
            guard !state.pendingEpisodeActions.contains(where: { $0.eventID == record.eventID }) else { continue }
            state.nextGeneration += 1
            state.pendingEpisodeActions.removeAll {
                GPodderReconciler.domainIdentity(for: $0.action)
                    == GPodderReconciler.domainIdentity(for: record.action)
            }
            state.pendingEpisodeActions.append(GPodderPendingEpisodeAction(
                eventID: record.eventID, generation: state.nextGeneration, action: record.action
            ))
        }
        try replaceState(with: state)
        try episodeActionJournal.remove(eventIDs: Set(staged.map(\.eventID)))
    }

    func acknowledgeSubscriptionIntents(_ uploaded: [GPodderSubscriptionIntent]) throws {
        let acknowledged = Set(uploaded.map { "\($0.eventID):\($0.generation)" })
        try updateState { state in
            state.pendingSubscriptionIntents.removeAll {
                acknowledged.contains("\($0.eventID):\($0.generation)")
            }
        }
    }

    func acknowledgeEpisodeActions(_ uploaded: [GPodderPendingEpisodeAction]) throws {
        let acknowledged = Set(uploaded.map { "\($0.eventID):\($0.generation)" })
        try updateState { state in
            state.pendingEpisodeActions.removeAll {
                acknowledged.contains("\($0.eventID):\($0.generation)")
            }
        }
    }

    func recordRemoteInbox(
        subscriptions: GPodderSubscriptionPullResult?,
        episodeActions: GPodderEpisodeActionPullResult?
    ) throws {
        try updateState { state in
            state.remoteInbox = GPodderRemoteInbox(
                subscriptions: subscriptions,
                episodeActions: episodeActions
            )
        }
    }
    func markSyncSuccessful(at date: Date = .now) throws {
        try updateState { state in
            state.lastSuccessfulSync = date
            state.remoteInbox = nil
        }
    }

    func needsDisconnectCleanup() -> Bool {
        hasPendingDisconnectCleanup()
    }

    func retryDisconnectCleanupIfNeeded() throws {
        guard needsDisconnectCleanup() else { return }
        try completeDisconnectCleanup()
    }

    func disconnect() throws {
        if !needsDisconnectCleanup() {
            beginDisconnectCleanup()
        }
        try completeDisconnectCleanup()
    }

    private func beginDisconnectCleanup() {
        journalBoundaryLock.lock(); defer { journalBoundaryLock.unlock() }
        let generation = defaults.integer(forKey: Key.journalGeneration)
        defaults.set(generation, forKey: Key.disconnectJournalGeneration)
        defaults.set(DisconnectCleanupStep.allCases.map(\.rawValue), forKey: Key.disconnectCleanupPendingSteps)
    }

    private nonisolated func hasPendingDisconnectCleanup() -> Bool {
        if defaults.object(forKey: Key.disconnectJournalGeneration) != nil {
            return true
        }
        if let pendingSteps = defaults.stringArray(forKey: Key.disconnectCleanupPendingSteps) {
            return pendingSteps.contains { DisconnectCleanupStep(rawValue: $0) != nil }
        }
        return defaults.bool(forKey: Key.legacyDisconnectCleanupRequired)
    }

    private func pendingDisconnectCleanupSteps() -> Set<DisconnectCleanupStep> {
        if let pendingSteps = defaults.stringArray(forKey: Key.disconnectCleanupPendingSteps) {
            let steps = Set(pendingSteps.compactMap(DisconnectCleanupStep.init(rawValue:)))
            if !steps.isEmpty { return steps }
        }
        return defaults.object(forKey: Key.disconnectJournalGeneration) != nil
            || defaults.bool(forKey: Key.legacyDisconnectCleanupRequired)
            ? Set(DisconnectCleanupStep.allCases)
            : []
    }

    private func completeDisconnectCleanupStep(_ step: DisconnectCleanupStep) {
        var pendingSteps = pendingDisconnectCleanupSteps()
        pendingSteps.remove(step)
        if pendingSteps.isEmpty {
            defaults.removeObject(forKey: Key.disconnectCleanupPendingSteps)
            defaults.removeObject(forKey: Key.legacyDisconnectCleanupRequired)
        } else {
            defaults.set(
                DisconnectCleanupStep.allCases.filter(pendingSteps.contains).map(\.rawValue),
                forKey: Key.disconnectCleanupPendingSteps
            )
        }
    }

    private func completeDisconnectCleanup() throws {
        var pendingSteps = pendingDisconnectCleanupSteps()
        var firstError: Error?
        func attempt(_ step: DisconnectCleanupStep, _ operation: () throws -> Void) {
            guard pendingSteps.contains(step) else { return }
            do {
                try operation()
                pendingSteps.remove(step)
                completeDisconnectCleanupStep(step)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        attempt(.configuration) {
            defaults.removeObject(forKey: Key.serverURL)
            defaults.removeObject(forKey: Key.username)
            defaults.removeObject(forKey: Key.deviceID)
            defaults.removeObject(forKey: Key.actionImportVersion)
        }
        attempt(.stateFile) { try removeStateFile() }
        let disconnectJournalGeneration = defaults.integer(forKey: Key.disconnectJournalGeneration)
        attempt(.subscriptionJournal) {
            try subscriptionIntentJournal.remove(journalGenerationsThrough: disconnectJournalGeneration)
        }
        attempt(.episodeJournal) {
            try episodeActionJournal.remove(journalGenerationsThrough: disconnectJournalGeneration)
        }
        attempt(.password) { try secrets.removeValue(for: Key.password) }
        attempt(.appToken) { try secrets.removeValue(for: Key.appToken) }
        if pendingSteps.isEmpty,
           defaults.object(forKey: Key.disconnectJournalGeneration) != nil {
            defaults.set(
                max(
                    defaults.integer(forKey: Key.journalGeneration),
                    disconnectJournalGeneration + 1
                ),
                forKey: Key.journalGeneration
            )
            defaults.removeObject(forKey: Key.disconnectJournalGeneration)
        }
        if let firstError { throw firstError }
    }

    private func removeStateFile() throws {
        do {
            try FileManager.default.removeItem(at: stateFileURL)
        } catch CocoaError.fileNoSuchFile {}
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
