import Foundation
import Observation
import PodKnotCore
// swiftlint:disable file_length
protocol GPodderTransport: Sendable {
    func testConnection() async throws
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult
    func pushSubscriptions(add: [String], remove: [String]) async throws -> GPodderSubscriptionPushResult
    func pullEpisodeActions(since: Int) async throws -> GPodderEpisodeActionPullResult
    func pushEpisodeActions(_ actions: [GPodderEpisodeAction]) async throws -> GPodderEpisodeActionPushResult
}
extension GPodderClient: GPodderTransport {}
typealias GPodderTransportFactory = @Sendable (GPodderConfiguration, String) -> any GPodderTransport
@MainActor
@Observable
final class GPodderSyncService {
    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let stateStore: GPodderStateStore
    @ObservationIgnored private let rssClient: RSSClient
    @ObservationIgnored private let transportFactory: GPodderTransportFactory
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncQueued = false
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var connectionGeneration = 0
    @ObservationIgnored private var isDisconnecting = false
    private(set) var configuration: GPodderConfiguration?
    private(set) var lastSuccessfulSync: Date?
    private(set) var isConnected = false
    private(set) var isConnecting = false
    private(set) var isSyncing = false
    private(set) var errorMessage: String?
    init(
        libraryStore: LibraryStore,
        stateStore: GPodderStateStore = GPodderStateStore(),
        rssClient: RSSClient = RSSClient(),
        transportFactory: @escaping GPodderTransportFactory = { configuration, password in
            GPodderClient(configuration: configuration, password: password)
        }
    ) {
        self.libraryStore = libraryStore
        self.stateStore = stateStore
        self.rssClient = rssClient
        self.transportFactory = transportFactory
        configuration = stateStore.configurationSnapshot()
        libraryStore.onSyncMutation = { [weak self, stateStore] mutation in
            switch mutation {
            case let .subscription(url, isSubscribed):
                try stateStore.stageSubscriptionIntent(
                    podcast: url.absoluteString,
                    operation: isSubscribed ? .follow : .unfollow
                )
            case let .episode(action):
                try stateStore.stageEpisodeAction(action.with(device: stateStore.deviceIDSnapshot()))
            }
            Task { @MainActor [weak self] in
                self?.enqueue()
            }
        }
    }
#if DEBUG
    convenience init(
        fixtureConfiguration: GPodderConfiguration,
        lastSuccessfulSync: Date,
        libraryStore: LibraryStore,
        stateStore: GPodderStateStore
    ) {
        self.init(libraryStore: libraryStore, stateStore: stateStore)
        configuration = fixtureConfiguration
        self.lastSuccessfulSync = lastSuccessfulSync
        isConnected = true
    }
#endif
    func testConnection(serverURL: URL, username: String, secret: String) async {
        guard !isDisconnecting else { return }
        connectionTask?.cancel()
        connectionTask = nil
        connectionGeneration += 1
        let generation = connectionGeneration
        isConnecting = true
        defer {
            if generation == connectionGeneration {
                isConnecting = false
            }
        }
        do {
            let configuration = try await candidateConfiguration(serverURL: serverURL, username: username)
            let secret = Self.normalizedSecret(secret)
            try await transportFactory(configuration, secret).testConnection()
            try Task.checkCancellation()
            guard generation == connectionGeneration else { return }
            errorMessage = nil
        } catch {
            guard generation == connectionGeneration else { return }
            errorMessage = message(for: error)
        }
    }
    func connect(serverURL: URL, username: String, secret: String) async {
        guard connectionTask == nil, !isDisconnecting else { return }
        connectionGeneration += 1
        let generation = connectionGeneration
        let task = Task { @MainActor [weak self] in
            guard let self else { return }; await self.finishConnect(
                serverURL: serverURL, username: username, secret: secret, generation: generation
            )
        }
        isConnecting = true
        connectionTask = task
        await task.value
    }
    func restore() async {
        do {
            guard let configuration = await stateStore.configuration() else {
                self.configuration = nil
                lastSuccessfulSync = nil
                isConnected = false
                errorMessage = nil
                return
            }
            let credentials = try await stateStore.credentials()
            let state = try await stateStore.loadState()
            self.configuration = configuration
            lastSuccessfulSync = state.lastSuccessfulSync
            isConnected = credentials.password?.isEmpty == false
            errorMessage = isConnected ? nil : "Missing sync password"
        } catch {
            configuration = nil
            lastSuccessfulSync = nil
            isConnected = false
            errorMessage = message(for: error)
        }
    }
    func disconnect() async {
        guard !isDisconnecting else { return }
        isDisconnecting = true
        connectionGeneration += 1
        isConnecting = false
        connectionTask?.cancel()
        connectionTask = nil
        configuration = nil
        lastSuccessfulSync = nil
        isConnected = false
        await cancelSync()
        do {
            try await stateStore.disconnect()
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
        isDisconnecting = false
    }
    func syncNow() async {
        guard isConnected, configuration != nil else { return }
        if let syncTask {
            syncQueued = true
            await syncTask.value
            return
        }
        startSync()
        await syncTask?.value
    }
    private func enqueue() {
        guard isConnected, configuration != nil else { return }
        queueSync()
    }
    private func queueSync() {
        guard isConnected else { return }
        guard syncTask == nil else {
            syncQueued = true
            return
        }
        startSync()
    }
    private func startSync() {
        isSyncing = true
        syncTask = Task { [weak self] in
            await self?.runSyncs()
        }
    }
    private func runSyncs() async {
        repeat {
            syncQueued = false
            do {
                try await syncTransaction()
            } catch is CancellationError {
                break
            } catch {
                errorMessage = message(for: error)
                guard syncQueued else { break }
            }
        } while syncQueued
        isSyncing = false
        syncTask = nil
    }
    func cancelSync() async {
        if let syncTask {
            syncTask.cancel()
            await syncTask.value
        }
        syncTask = nil
        syncQueued = false
        isSyncing = false
    }
    private func syncTransaction() async throws {
        guard let configuration else { return }
        try await stateStore.absorbStagedSubscriptionIntents()
        try await stateStore.absorbStagedEpisodeActions()
        let credentials = try await stateStore.credentials()
        guard let password = credentials.password, !password.isEmpty else {
            throw GPodderSyncError.missingPassword
        }
        let transport = transportFactory(configuration, password)
        let subscriptions = try await syncSubscriptions(with: transport)
        try await syncActions(
            with: transport,
            deviceID: configuration.deviceID,
            subscriptions: subscriptions
        )
        let completedAt = Date()
        try await stateStore.markSyncSuccessful(at: completedAt)
        lastSuccessfulSync = completedAt
        errorMessage = nil
    }
}
private extension GPodderSyncService {
    private func syncSubscriptions(
        with transport: any GPodderTransport
    ) async throws -> GPodderSubscriptionPullResult {
        let state = try await stateStore.loadState()
        let outbox = state.pendingSubscriptionIntents
        let subscriptions = try await transport.pullSubscriptions(since: state.subscriptionCursor)
        try Task.checkCancellation()
        try await stateStore.recordRemoteInbox(subscriptions: subscriptions, episodeActions: nil)
        try await apply(subscriptions: subscriptions)
        try await stateStore.updateState {
            $0.subscriptionCursor = max($0.subscriptionCursor, subscriptions.timestamp)
        }
        try Task.checkCancellation()
        guard !outbox.isEmpty else { return subscriptions }
        let result = try await transport.pushSubscriptions(
            add: outbox.filter { $0.operation == .follow }.map(\.podcast),
            remove: outbox.filter { $0.operation == .unfollow }.map(\.podcast)
        )
        try await apply(result.rewrites)
        try await stateStore.acknowledgeSubscriptionIntents(outbox)
        return subscriptions
    }
    private func syncActions(
        with transport: any GPodderTransport,
        deviceID: String,
        subscriptions: GPodderSubscriptionPullResult
    ) async throws {
        let state = try await stateStore.loadState()
        let needsActionImport = await stateStore.needsActionImport()
        let outbox = state.pendingEpisodeActions
        let actions = try await transport.pullEpisodeActions(since: needsActionImport ? 0 : state.actionCursor)
        try Task.checkCancellation()
        try await stateStore.recordRemoteInbox(subscriptions: subscriptions, episodeActions: actions)
        let pending = (try await stateStore.loadState()).pendingEpisodeActions
        let stagedActions = try stateStore.stagedEpisodeActions()
        let reconciliation = await Task.detached(priority: .userInitiated) {
            GPodderReconciler.reconcile(
                remoteActions: actions.actions,
                pendingActions: pending,
                stagedActions: stagedActions,
                deviceID: deviceID
            )
        }.value
        try Task.checkCancellation()
        try libraryStore.applyRemoteEpisodeActions(reconciliation.remoteActions)
        let settled = reconciliation.acknowledgedLocalActions + reconciliation.supersededLocalActions
        let settledKeys = Set(settled.map { "\($0.eventID):\($0.generation)" })
        try await stateStore.updateState { state in
            if let timestamp = actions.serverTimestamp {
                state.actionCursor = timestamp
            }
            state.pendingEpisodeActions.removeAll {
                settledKeys.contains("\($0.eventID):\($0.generation)")
            }
        }
        if needsActionImport {
            await stateStore.markActionImportCurrent()
        }
        try Task.checkCancellation()
        let actionsToPush = outbox.filter { !settledKeys.contains("\($0.eventID):\($0.generation)") }
        guard !actionsToPush.isEmpty else { return }
        let result = try await transport.pushEpisodeActions(actionsToPush.map(\.action))
        try await apply(result.rewrites)
        try await stateStore.acknowledgeEpisodeActions(actionsToPush)
    }
    private func apply(subscriptions: GPodderSubscriptionPullResult) async throws {
        for rawURL in subscriptions.add {
            guard let url = FeedURLNormalizer.normalize(rawURL) else { continue }
            let pending = try await stateStore.loadState().pendingSubscriptionIntents
            let staged = try stateStore.stagedSubscriptionIntents()
            guard !pending.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
                && !staged.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
            else { continue }
            switch try await rssClient.fetch(url: url) {
            case .modified(let podcast, _):
                let pending = try await stateStore.loadState().pendingSubscriptionIntents
                let staged = try stateStore.stagedSubscriptionIntents()
                guard !pending.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
                    && !staged.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
                else { continue }
                _ = try libraryStore.applyRemoteFollow(podcast)
            case .notModified, .failure:
                throw GPodderSyncError.feedUnavailable
            }
        }
        for rawURL in subscriptions.remove {
            guard let url = FeedURLNormalizer.normalize(rawURL) else { continue }
            let pending = try await stateStore.loadState().pendingSubscriptionIntents
            let staged = try stateStore.stagedSubscriptionIntents()
            guard !pending.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
                && !staged.contains(where: { Self.canonicalFeedURL($0.podcast) == Self.canonicalFeedURL(rawURL) })
            else { continue }
            try libraryStore.applyRemoteUnfollow(podcastURL: url)
        }
    }
    private func apply(_ rewrites: [GPodderURLRewrite]) async throws {
        let rewrites = rewrites.compactMap { rewrite -> (URL, URL)? in
            guard let oldURL = FeedURLNormalizer.normalize(rewrite.oldURL),
                  let newURL = FeedURLNormalizer.normalize(rewrite.newURL)
            else {
                return nil
            }
            return (oldURL, newURL)
        }
        guard !rewrites.isEmpty else { return }
        try await stateStore.updateState { state in
            state.pendingSubscriptionIntents = state.pendingSubscriptionIntents.map { intent in
                let podcast = Self.rewritten(intent.podcast, using: rewrites)
                guard podcast != intent.podcast else { return intent }
                return GPodderSubscriptionIntent(
                    eventID: intent.eventID,
                    generation: intent.generation,
                    podcast: podcast,
                    operation: intent.operation
                )
            }
            state.pendingEpisodeActions = state.pendingEpisodeActions.map { pending in
                let action = pending.action.with(podcast: Self.rewritten(pending.action.podcast, using: rewrites))
                guard action != pending.action else { return pending }
                return GPodderPendingEpisodeAction(
                    eventID: pending.eventID,
                    generation: pending.generation,
                    action: action
                )
            }
        }
    }
    private func finishConnect(
        serverURL: URL,
        username: String,
        secret: String,
        generation: Int
    ) async {
        defer {
            if generation == connectionGeneration {
                connectionTask = nil
                isConnecting = false
            }
        }
        do {
            let candidate = try await candidateConfiguration(serverURL: serverURL, username: username)
            let secret = Self.normalizedSecret(secret)
            guard generation == connectionGeneration else { return }
            try await transportFactory(candidate, secret).testConnection()
            try Task.checkCancellation()
            guard generation == connectionGeneration else { return }
            let replacesExistingAccount = configuration != nil
            configuration = nil
            lastSuccessfulSync = nil; isConnected = false
            await cancelSync()
            guard try await prepareForConnection(
                replacesExistingAccount: replacesExistingAccount,
                generation: generation
            ) else { return }
            let configuration = try await stateStore.saveConfiguration(
                serverURL: candidate.serverURL,
                username: candidate.username,
                password: secret,
                appToken: nil
            )
            guard generation == connectionGeneration else { return }
            self.configuration = configuration
            isConnected = true
            await syncNow()
        } catch {
            guard generation == connectionGeneration else { return }
            errorMessage = message(for: error)
        }
    }
    private func prepareForConnection(replacesExistingAccount: Bool, generation: Int) async throws -> Bool {
        guard generation == connectionGeneration else { return false }
        let needsDisconnectCleanup = await stateStore.needsDisconnectCleanup()
        if needsDisconnectCleanup {
            try await stateStore.retryDisconnectCleanupIfNeeded()
        }
        guard generation == connectionGeneration else { return false }
        let hasStoredConfiguration = await stateStore.configuration() != nil
        guard generation == connectionGeneration else { return false }
        if !needsDisconnectCleanup && (replacesExistingAccount || hasStoredConfiguration) {
            try await stateStore.disconnect()
        }
        return generation == connectionGeneration
    }
    private func candidateConfiguration(serverURL: URL, username: String) async throws -> GPodderConfiguration {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let serverURLString = serverURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, let serverURL = URL(string: serverURLString) else {
            throw GPodderError.invalidServerURL
        }
        return GPodderConfiguration(
            serverURL: serverURL,
            username: username,
            deviceID: stateStore.deviceIDSnapshot()
        )
    }
    nonisolated private static func normalizedSecret(_ secret: String) -> String {
        secret.trimmingCharacters(in: .newlines)
    }
    nonisolated private static func canonicalFeedURL(_ rawURL: String) -> String {
        FeedURLNormalizer.normalize(rawURL)?.absoluteString ?? rawURL
    }
    nonisolated private static func rewritten(_ rawURL: String, using rewrites: [(URL, URL)]) -> String {
        guard var url = FeedURLNormalizer.normalize(rawURL) else { return rawURL }
        for (oldURL, newURL) in rewrites where url == oldURL {
            url = newURL
        }
        return url.absoluteString
    }
    private func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Sync failed"
    }
}
private enum GPodderSyncError: LocalizedError {
    case missingPassword, feedUnavailable
    var errorDescription: String? {
        switch self {
        case .missingPassword: "Missing sync password"
        case .feedUnavailable: "Couldn’t load a synced feed"
        }
    }
}
// swiftlint:enable file_length
