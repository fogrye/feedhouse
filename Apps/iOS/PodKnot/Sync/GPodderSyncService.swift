import Foundation
import Observation
import PodKnotCore

protocol GPodderTransport: Sendable {
    func testConnection() async throws -> GPodderServerCapabilities
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult
    func pushSubscriptions(add: [String], remove: [String]) async throws -> GPodderSubscriptionPushResult
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult
    func pushEpisodeActions(_ actions: [GPodderEpisodeAction]) async throws -> GPodderEpisodeActionPushResult
}

extension GPodderClient: GPodderTransport {}

typealias GPodderTransportFactory = @Sendable (GPodderConfiguration, String) -> any GPodderTransport
typealias GPodderClock = @Sendable () -> Date
typealias GPodderSleep = @Sendable (Duration) async throws -> Void

@MainActor
@Observable
final class GPodderSyncService {
    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let stateStore: GPodderStateStore
    @ObservationIgnored private let rssClient: RSSClient
    @ObservationIgnored private let transportFactory: GPodderTransportFactory
    @ObservationIgnored private let now: GPodderClock
    @ObservationIgnored private let sleep: GPodderSleep

    @ObservationIgnored private var transport: (any GPodderTransport)?
    @ObservationIgnored private var capabilities: GPodderServerCapabilities?
    @ObservationIgnored private var accountGeneration: UUID?
    @ObservationIgnored private var sessionVersion = 0
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var playbackDelayTask: Task<Void, Never>?
    @ObservationIgnored private var subscriptionRequests: [SubscriptionRequest] = []
    @ObservationIgnored private var playbackRequests: [PlaybackRequest] = []
    @ObservationIgnored private var activeSubscriptionRequest: SubscriptionRequest?
    @ObservationIgnored private var activePlaybackRequest: PlaybackRequest?
    @ObservationIgnored private var playbackSyncSuspended = false
    @ObservationIgnored private var subscriptionWorkerError: Error?
    @ObservationIgnored private var playbackWorkerError: Error?
    @ObservationIgnored private weak var playbackController: PlaybackController?

    private(set) var configuration: GPodderConfiguration?
    private(set) var lastSuccessfulSync: Date?
    private(set) var isConnected = false
    private(set) var isConnecting = false
    private(set) var isSyncingSubscriptions = false
    private(set) var isSyncingPlayback = false
    private(set) var errorMessage: String?

    private enum SubscriptionRequest: Equatable {
        case pull(forceCurrent: Bool, hydrate: Bool)
        case push
        case cycle(forceCurrent: Bool, hydrate: Bool)
    }

    private enum PlaybackRequest: Equatable {
        case pull(GPodderEpisodeActionQuery)
        case push
        case cycle(forceFull: Bool, allowInitialFull: Bool)
        case podcast(FeedID)
        case backfill(Set<FeedID>)
    }

    init(
        libraryStore: LibraryStore,
        stateStore: GPodderStateStore = GPodderStateStore(),
        rssClient: RSSClient = RSSClient(),
        transportFactory: @escaping GPodderTransportFactory = { configuration, secret in
            GPodderClient(configuration: configuration, password: secret)
        },
        now: @escaping GPodderClock = Date.init,
        sleep: @escaping GPodderSleep = { try await Task.sleep(for: $0) }
    ) {
        self.libraryStore = libraryStore
        self.stateStore = stateStore
        self.rssClient = rssClient
        self.transportFactory = transportFactory
        self.now = now
        self.sleep = sleep
        libraryStore.onSyncNeeded = { [weak self] domain, urgency in
            guard let self else { return }
            switch domain {
            case .subscriptions:
                self.scheduleSubscriptionCycle()
            case .playback:
                self.schedulePlaybackPush(urgency: urgency)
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

    func bindPlaybackController(_ controller: PlaybackController) {
        playbackController = controller
        controller.bindPlaybackBoundary { [weak self] in
            Task { @MainActor in
                self?.schedulePlaybackPush(urgency: .immediate)
            }
        }
    }

    func testConnection(serverURL: URL, username: String, secret: String) async {
        let (version, previous) = beginConnection()
        await previous?.value
        defer { finishConnection(version: version) }
        do {
            let candidate = try candidateConfiguration(serverURL: serverURL, username: username)
            let candidateTransport = transportFactory(candidate, Self.normalizedSecret(secret))
            _ = try await candidateTransport.testConnection()
            try checkConnection(version)
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            guard version == sessionVersion else { return }
            errorMessage = message(for: error)
        }
    }

    func connect(
        serverURL: URL,
        username: String,
        secret: String,
        strategy: GPodderConnectionStrategy
    ) async {
        let (version, previous) = beginConnection()
        await previous?.value
        guard version == sessionVersion else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await finishConnect(
                serverURL: serverURL,
                username: username,
                secret: secret,
                strategy: strategy,
                version: version
            )
        }
        connectionTask = task
        await task.value
    }

    func restore() async {
        let (version, previous) = beginConnection()
        await previous?.value
        guard version == sessionVersion else { return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.finishRestore(version: version)
        }
        connectionTask = task
        await task.value
    }

    private func finishRestore(version: Int) async {
        defer { finishConnection(version: version) }
        do {
            try checkConnection(version)
            try await libraryStore.importLegacySyncState(from: stateStore)
            try checkConnection(version)
            let account = try await libraryStore.syncAccount()
            try checkConnection(version)
            guard let account else {
                clearConnection()
                errorMessage = nil
                return
            }
            let credentials = try await stateStore.credentials()
            try checkConnection(version)
            guard let secret = credentials.appToken ?? credentials.password, !secret.isEmpty else {
                clearConnection()
                errorMessage = "Missing sync password"
                return
            }
            let restoredConfiguration = GPodderConfiguration(
                serverURL: account.serverURL,
                username: account.username,
                deviceID: account.deviceID
            )
            let restoredTransport = transportFactory(restoredConfiguration, secret)
            let restoredCapabilities = try await restoredTransport.testConnection()
            try checkConnection(version)
            configuration = restoredConfiguration
            transport = restoredTransport
            capabilities = restoredCapabilities
            accountGeneration = account.generation
            lastSuccessfulSync = account.lastSuccessfulSync
            isConnected = true
            playbackSyncSuspended = false
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            guard version == sessionVersion else { return }
            clearConnection()
            errorMessage = message(for: error)
        }
    }

    func disconnect() async {
        sessionVersion += 1
        let version = sessionVersion
        let previous = connectionTask
        previous?.cancel()
        connectionTask = nil
        await previous?.value
        guard version == sessionVersion else { return }
        isConnecting = false
        await cancelSync()
        guard version == sessionVersion else { return }
        do {
            try await libraryStore.removeSyncAccount()
            guard version == sessionVersion else { return }
            try await stateStore.removeCredentials()
            guard version == sessionVersion else { return }
            clearConnection()
            errorMessage = nil
        } catch {
            clearConnection()
            errorMessage = message(for: error)
        }
    }

    func pullSubscriptions(forceCurrent: Bool = false) async {
        await submitSubscription(.pull(forceCurrent: forceCurrent, hydrate: true))
    }

    func pushSubscriptions() async {
        await submitSubscription(.cycle(forceCurrent: false, hydrate: true))
    }

    func pullPlayback(query: GPodderEpisodeActionQuery) async {
        playbackSyncSuspended = false
        await submitPlayback(.pull(query))
    }

    func pushPlayback() async {
        playbackSyncSuspended = false
        await submitPlayback(.push)
    }

    func syncStartup() async {
        async let subscriptions: Void = submitSubscription(.cycle(forceCurrent: false, hydrate: true))
        playbackSyncSuspended = false
        async let playback: Void = submitPlayback(.cycle(forceFull: false, allowInitialFull: true))
        _ = await (subscriptions, playback)
    }

    func syncForegroundIfStale() async {
        let version = sessionVersion
        guard isConnected, let account = try? await libraryStore.syncAccount() else { return }
        guard version == sessionVersion, account.generation == accountGeneration else { return }
        playbackSyncSuspended = false
        let markers = (try? await libraryStore.syncMarkers()) ?? []
        guard version == sessionVersion, account.generation == accountGeneration else { return }
        let subscriptionPending = markers.contains {
            $0.generation == account.generation && $0.domain == .subscriptions
        }
        let playbackPending = markers.contains {
            $0.generation == account.generation && $0.domain == .playback
        }
        let subscriptionStale = isStale(account.subscriptionLastPulledAt)
        let playbackStale = isStale(account.actionLastPulledAt)
        async let subscriptions = syncForegroundSubscriptions(
            stale: subscriptionStale,
            hasPendingMarkers: subscriptionPending
        )
        async let playback = syncForegroundPlayback(
            stale: playbackStale,
            hasPendingMarkers: playbackPending
        )
        _ = await (subscriptions, playback)
    }

    private func syncForegroundSubscriptions(stale: Bool, hasPendingMarkers: Bool) async {
        guard stale || hasPendingMarkers else { return }
        if stale {
            await submitSubscription(hasPendingMarkers
                ? .cycle(forceCurrent: false, hydrate: true)
                : .pull(forceCurrent: false, hydrate: true))
        } else {
            await submitSubscription(.push)
        }
    }

    private func syncForegroundPlayback(stale: Bool, hasPendingMarkers: Bool) async {
        guard stale || hasPendingMarkers else { return }
        if stale {
            await submitPlayback(.cycle(forceFull: false, allowInitialFull: true))
        } else {
            await submitPlayback(.push)
        }
    }

    private func isStale(_ pulledAt: Date?) -> Bool {
        pulledAt.map { now().timeIntervalSince($0) >= 300 } ?? true
    }

    func syncNow() async {
        async let subscriptions: Void = submitSubscription(.cycle(forceCurrent: true, hydrate: true))
        playbackSyncSuspended = false
        async let playback: Void = submitPlayback(.cycle(forceFull: true, allowInitialFull: true))
        _ = await (subscriptions, playback)
    }


    func syncPodcast(_ feedID: FeedID) async {
        playbackSyncSuspended = false
        await submitPlayback(.podcast(feedID))
    }

    func syncInBackground() async throws {
        try await playbackController?.flushPersistence()
        subscriptionWorkerError = nil
        playbackWorkerError = nil
        async let subscriptions: Void = submitSubscription(.cycle(forceCurrent: false, hydrate: false))
        playbackSyncSuspended = false
        async let playback: Void = submitPlayback(.cycle(forceFull: false, allowInitialFull: false))
        _ = await (subscriptions, playback)
        if let subscriptionWorkerError { throw subscriptionWorkerError }
        if let playbackWorkerError { throw playbackWorkerError }
    }

    func cancelSync() async {
        playbackSyncSuspended = true
        playbackDelayTask?.cancel()
        playbackDelayTask = nil
        subscriptionTask?.cancel()
        playbackTask?.cancel()
        let tasks = [subscriptionTask, playbackTask].compactMap { $0 }
        for task in tasks { await task.value }
        subscriptionTask = nil
        playbackTask = nil
        subscriptionRequests.removeAll()
        playbackRequests.removeAll()
        isSyncingSubscriptions = false
        isSyncingPlayback = false
    }
    func cancelPlaybackSync() async {
        playbackSyncSuspended = true
        playbackDelayTask?.cancel()
        playbackDelayTask = nil
        playbackTask?.cancel()
        if let playbackTask { await playbackTask.value }
        playbackTask = nil
        playbackRequests.removeAll()
        activePlaybackRequest = nil
        isSyncingPlayback = false
    }

    private func finishConnect(
        serverURL: URL,
        username: String,
        secret: String,
        strategy: GPodderConnectionStrategy,
        version: Int
    ) async {
        defer { finishConnection(version: version) }
        do {
            let deviceID = await stateStore.candidateDeviceID()
            try checkConnection(version)
            let candidate = try candidateConfiguration(
                serverURL: serverURL,
                username: username,
                deviceID: deviceID
            )
            let normalizedSecret = Self.normalizedSecret(secret)
            let candidateTransport = transportFactory(candidate, normalizedSecret)
            let candidateCapabilities = try await candidateTransport.testConnection()
            try checkConnection(version)
            await cancelSync()
            try checkConnection(version)
            let currentSubscriptions = try await candidateTransport.pullCurrentSubscriptions()
            try checkConnection(version)
            let subscriptions: GPodderSubscriptionPullResult
            if candidateCapabilities.kind == .standard && currentSubscriptions.timestamp == 0 {
                let delta = try await candidateTransport.pullSubscriptions(since: 0)
                try checkConnection(version)
                subscriptions = Self.mergingSubscriptionSnapshot(currentSubscriptions, delta: delta)
            } else {
                subscriptions = currentSubscriptions
            }
            let actions = try await candidateTransport.pullEpisodeActions(query: .full)
            try checkConnection(version)

            let previousCredentials = try await stateStore.credentials()
            try checkConnection(version)
            let credentialRevision: UUID
            do {
                credentialRevision = try await stateStore.saveCredentials(
                    password: normalizedSecret,
                    appToken: nil
                )
            } catch GPodderStateStoreError.credentialRollbackFailed {
                guard version == sessionVersion else { return }
                throw await recoverCredentialRollbackFailure()
            }
            let generation = UUID()
            let account: SyncAccountSnapshot
            do {
                try checkConnection(version)
                guard await stateStore.hasCredentialRevision(credentialRevision) else {
                    throw CancellationError()
                }
                try checkConnection(version)

                account = try await libraryStore.commitSyncBaseline(
                    configuration: candidate,
                    generation: generation,
                    subscriptions: subscriptions,
                    actions: actions,
                    strategy: strategy,
                    activeEpisodeID: playbackController?.activeEpisodeID,
                    at: now(),
                    validating: { try self.checkConnection(version) }
                )
            } catch {
                let commitError = error
                do {
                    try await stateStore.restoreCredentials(
                        previousCredentials,
                        ifRevision: credentialRevision
                    )
                } catch {
                    guard version == sessionVersion else { return }
                    throw await recoverCredentialRollbackFailure()
                }
                throw commitError
            }
            try checkConnection(version)
            configuration = candidate
            transport = candidateTransport
            capabilities = candidateCapabilities
            accountGeneration = generation
            lastSuccessfulSync = account.lastSuccessfulSync
            isConnected = true
            playbackSyncSuspended = false
            errorMessage = nil

            let hydrated = await hydrateFeeds(
                feedIDs: nil,
                version: version,
                generation: generation
            )
            try checkConnection(version)
            if !hydrated.isEmpty {
                try await scheduleHydratedFeedBackfill(hydrated, version: version, generation: generation)
            }
        } catch is CancellationError {
        } catch {
            guard version == sessionVersion else { return }
            if isConnected { playbackSyncSuspended = false }
            errorMessage = message(for: error)
        }
    }

    private func submitSubscription(_ request: SubscriptionRequest) async {
        guard isConnected, transport != nil else { return }
        let activePull = activeSubscriptionRequest == request && {
            if case .pull = request { return true }
            return false
        }()
        if !activePull && !subscriptionRequests.contains(request) {
            subscriptionRequests.append(request)
        }
        startSubscriptionWorkerIfNeeded()
        await subscriptionTask?.value
    }
    private func submitPlayback(_ request: PlaybackRequest) async {
        guard !playbackSyncSuspended, isConnected, transport != nil else { return }
        let activePull = activePlaybackRequest == request && {
            switch request {
            case .pull, .podcast, .backfill: return true
            case .push, .cycle: return false
            }
        }()
        if !activePull && !playbackRequests.contains(request) {
            playbackRequests.append(request)
        }
        startPlaybackWorkerIfNeeded()
        await playbackTask?.value
    }

    private func scheduleSubscriptionCycle() {
        guard isConnected else { return }
        let request = SubscriptionRequest.cycle(forceCurrent: false, hydrate: true)
        if !subscriptionRequests.contains(request) {
            subscriptionRequests.append(request)
        }
        startSubscriptionWorkerIfNeeded()
    }

    private func schedulePlaybackPush(urgency: GPodderSyncUrgency) {
        guard !playbackSyncSuspended, isConnected else { return }
        if urgency == .immediate {
            playbackDelayTask?.cancel()
            playbackDelayTask = nil
            let request = PlaybackRequest.push
            if !playbackRequests.contains(request) { playbackRequests.append(request) }
            startPlaybackWorkerIfNeeded()
            return
        }
        guard playbackDelayTask == nil else { return }
        playbackDelayTask = Task { @MainActor [weak self, sleep] in
            do {
                try await sleep(.seconds(300))
                guard let self, !Task.isCancelled else { return }
                self.playbackDelayTask = nil
                await self.submitPlayback(.push)
                if (try? await self.libraryStore.syncMarkers().contains { $0.domain == .playback }) == true {
                    self.schedulePlaybackPush(urgency: .deferred)
                }
            } catch {
            }
        }
    }

    private func startSubscriptionWorkerIfNeeded() {
        guard subscriptionTask == nil, !subscriptionRequests.isEmpty else { return }
        isSyncingSubscriptions = true
        subscriptionTask = Task { @MainActor [weak self] in
            await self?.runSubscriptionWorker()
        }
    }

    private func startPlaybackWorkerIfNeeded() {
        guard !playbackSyncSuspended,
              playbackTask == nil,
              !playbackRequests.isEmpty
        else { return }
        isSyncingPlayback = true
        playbackTask = Task { @MainActor [weak self] in
            await self?.runPlaybackWorker()
        }
    }

    private func runSubscriptionWorker() async {
        while !subscriptionRequests.isEmpty, !Task.isCancelled {
            let request = subscriptionRequests.removeFirst()
            activeSubscriptionRequest = request
            let version = sessionVersion
            do {
                let context = try syncContext()
                try await performSubscription(request)
                await recordSyncSuccess(context: context)
            } catch is CancellationError {
                activeSubscriptionRequest = nil
                break
            } catch {
                guard version == sessionVersion, !Task.isCancelled else { break }
                subscriptionWorkerError = error
                errorMessage = message(for: error)
            }
            activeSubscriptionRequest = nil
        }
        activeSubscriptionRequest = nil
        subscriptionTask = nil
        isSyncingSubscriptions = false
    }

    private func runPlaybackWorker() async {
        while !playbackRequests.isEmpty, !Task.isCancelled {
            let request = playbackRequests.removeFirst()
            activePlaybackRequest = request
            let version = sessionVersion
            do {
                let context = try syncContext()
                try await performPlayback(request)
                await recordSyncSuccess(context: context)
            } catch is CancellationError {
                activePlaybackRequest = nil
                break
            } catch {
                guard version == sessionVersion, !Task.isCancelled else { break }
                playbackWorkerError = error
                errorMessage = message(for: error)
            }
            activePlaybackRequest = nil
        }
        activePlaybackRequest = nil
        playbackTask = nil
        isSyncingPlayback = false
    }

    private func performSubscription(_ request: SubscriptionRequest) async throws {
        switch request {
        case .pull(let forceCurrent, let hydrate):
            _ = try await pullSubscriptionsFromServer(forceCurrent: forceCurrent, hydrate: hydrate)
        case .push:
            _ = try await pullSubscriptionsFromServer(forceCurrent: false, hydrate: true)
            try await pushSubscriptionsToServer()
        case .cycle(let forceCurrent, let hydrate):
            _ = try await pullSubscriptionsFromServer(forceCurrent: forceCurrent, hydrate: hydrate)
            try await pushSubscriptionsToServer()
        }
    }

    private func performPlayback(_ request: PlaybackRequest) async throws {
        switch request {
        case .pull(let query):
            try await pullPlaybackFromServer(query)
        case .push:
            try await pushPlaybackToServer()
        case .cycle(let forceFull, let allowInitialFull):
            let account = try await requireAccount()
            let query = playbackQuery(
                account: account,
                forceFull: forceFull,
                allowInitialFull: allowInitialFull
            )
            try await pullPlaybackFromServer(query)
            try await pushPlaybackToServer()
        case .podcast(let feedID):
            try await syncPodcastFromServer(feedID)
        case .backfill(let feedIDs):
            let context = try syncContext()
            try await backfillHydratedFeeds(
                Array(feedIDs),
                version: context.version,
                generation: context.generation
            )
        }
    }

    @discardableResult
    private func pullSubscriptionsFromServer(
        forceCurrent: Bool,
        hydrate: Bool
    ) async throws -> [FeedID] {
        let context = try syncContext()
        let account = try await requireAccount(generation: context.generation)
        let needsCurrentSnapshot = forceCurrent || account.subscriptionCursor == 0
        var result = try await (needsCurrentSnapshot
            ? context.transport.pullCurrentSubscriptions()
            : context.transport.pullSubscriptions(since: account.subscriptionCursor))
        try await checkSyncContext(context)
        var preservingUnchangedMarkers = false
        var explicitlyChangedURLs = [String]()
        if needsCurrentSnapshot,
           context.capabilities.kind == .standard,
           result.timestamp == 0 {
            let delta = try await context.transport.pullSubscriptions(since: 0)
            try await checkSyncContext(context)
            preservingUnchangedMarkers = true
            explicitlyChangedURLs = delta.add + delta.remove
            result = Self.mergingSubscriptionSnapshot(result, delta: delta)
        }
        _ = try await libraryStore.commitRemoteSubscriptions(
            additions: result.add.compactMap(URL.init(string:)),
            removals: result.remove.compactMap(URL.init(string:)),
            cursor: result.timestamp,
            pulledAt: now(),
            replaceAll: needsCurrentSnapshot,
            preservingUnchangedMarkers: preservingUnchangedMarkers,
            explicitlyChangedURLs: explicitlyChangedURLs,
            expectedGeneration: context.generation,
            validating: { try self.validateSyncContext(context) }
        )
        guard hydrate else { return [] }
        let hydrated = await hydrateFeeds(
            feedIDs: nil,
            version: context.version,
            generation: context.generation
        )
        try await checkSyncContext(context)
        if !hydrated.isEmpty {
            try await scheduleHydratedFeedBackfill(
                hydrated,
                version: context.version,
                generation: context.generation
            )
        }
        return hydrated
    }

    private func pushSubscriptionsToServer() async throws {
        let context = try syncContext()
        try validateSyncContext(context)
        let markers = try await libraryStore.syncMarkers().filter {
            $0.generation == context.generation && $0.domain == .subscriptions
        }
        guard !markers.isEmpty else { return }
        var additions = [String]()
        var removals = [String]()
        for marker in markers {
            guard case let .subscription(url, isSubscribed) = marker.payload else { continue }
            if isSubscribed {
                additions.append(url.absoluteString)
            } else {
                removals.append(url.absoluteString)
            }
        }
        _ = try await context.transport.pushSubscriptions(add: additions, remove: removals)
        try await checkSyncContext(context)
        try await libraryStore.acknowledgeSyncMarkers(
            markers,
            expectedGeneration: context.generation,
            validating: { try self.validateSyncContext(context) }
        )
    }

    private func pullPlaybackFromServer(
        _ query: GPodderEpisodeActionQuery,
        backfillFeedIDs: Set<FeedID> = []
    ) async throws {
        let context = try syncContext()
        let result = try await context.transport.pullEpisodeActions(query: query)
        try await checkSyncContext(context)
        let account = try await requireAccount(generation: context.generation)
        try await libraryStore.commitRemoteEpisodeActions(
            result.actions,
            cursor: result.serverTimestamp ?? account.actionCursor,
            pulledAt: now(),
            isFullPull: query == .full,
            activeEpisodeID: playbackController?.activeEpisodeID,
            backfillFeedIDs: query == .full ? backfillFeedIDs : [],
            expectedGeneration: context.generation,
            validating: { try self.validateSyncContext(context) }
        )
    }

    private func pushPlaybackToServer() async throws {
        let context = try syncContext()
        try await playbackController?.flushPersistence()
        try validateSyncContext(context)
        let markers = try await libraryStore.syncMarkers().filter {
            $0.generation == context.generation && $0.domain == .playback
        }
        try validateSyncContext(context)
        let actions = markers.compactMap { marker -> GPodderEpisodeAction? in
            guard case let .playback(action) = marker.payload else { return nil }
            return action.with(device: configuration?.deviceID)
        }
        guard !actions.isEmpty else { return }
        _ = try await context.transport.pushEpisodeActions(actions)
        try await checkSyncContext(context)
        try await libraryStore.acknowledgeSyncMarkers(
            markers,
            expectedGeneration: context.generation,
            validating: { try self.validateSyncContext(context) }
        )
    }

    private func syncPodcastFromServer(_ feedID: FeedID) async throws {
        let context = try syncContext()
        let hydrated = await hydrateFeeds(
            feedIDs: [feedID],
            version: context.version,
            generation: context.generation
        )
        try await checkSyncContext(context)
        if !hydrated.isEmpty {
            try await backfillHydratedFeeds(
                hydrated,
                version: context.version,
                generation: context.generation
            )
            return
        }
        guard let podcast = libraryStore.podcast(feedID: feedID) else { return }
        if context.capabilities.kind == .standard {
            let cursor = try await libraryStore.podcastActionCursors()
                .first { $0.generation == context.generation && $0.feedID == feedID }?.cursor ?? 0
            let result = try await context.transport.pullEpisodeActions(
                query: .podcast(url: podcast.requestedURL.absoluteString, since: cursor)
            )
            try await checkSyncContext(context)
            try await libraryStore.commitRemotePodcastActions(
                result.actions,
                feedID: feedID,
                cursor: result.serverTimestamp ?? cursor,
                pulledAt: now(),
                activeEpisodeID: playbackController?.activeEpisodeID,
                expectedGeneration: context.generation,
                validating: { try self.validateSyncContext(context) }
            )
        } else {
            let account = try await requireAccount(generation: context.generation)
            let cursor = try await libraryStore.podcastActionCursors()
                .first { $0.generation == context.generation && $0.feedID == feedID }
            let actionPullIsStale = account.actionLastPulledAt.map {
                now().timeIntervalSince($0) >= 300
            } ?? true
            if actionPullIsStale {
                if let cursor, cursor.lastPulledAt != nil {
                    try await pullPlaybackFromServer(.incremental(since: account.actionCursor))
                } else {
                    try await pullPlaybackFromServer(.full, backfillFeedIDs: [feedID])
                }
            }
        }
    }
    private func hydrateFeeds(
        feedIDs: Set<FeedID>?,
        version: Int,
        generation: UUID
    ) async -> [FeedID] {
        guard let candidates = try? await libraryStore.hydrationCandidates(now: now(), feedIDs: feedIDs),
              !candidates.isEmpty
        else { return [] }
        guard version == sessionVersion, generation == accountGeneration else { return [] }
        var resolved = [FeedID]()
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let batch = Array(candidates[start..<min(start + 3, candidates.count)])
            let outcomes = await withTaskGroup(
                of: (FeedID, FeedFetchOutcome?).self,
                returning: [(FeedID, FeedFetchOutcome?)].self
            ) { group in
                for candidate in batch {
                    group.addTask { [rssClient, now] in
                        let outcome = try? await rssClient.fetch(
                            url: candidate.url,
                            now: now()
                        )
                        return (candidate.feedID, outcome)
                    }
                }
                var values = [(FeedID, FeedFetchOutcome?)]()
                for await value in group { values.append(value) }
                return values
            }
            for (feedID, outcome) in outcomes {
                guard version == sessionVersion, generation == accountGeneration else {
                    return resolved
                }
                do {
                    switch outcome {
                    case .modified(let podcast, let metadata):
                        try await libraryStore.commitHydratedPodcast(
                            podcast, feedID: feedID, metadata: metadata,
                            expectedGeneration: generation,
                            validating: { try self.validateFeedSession(version: version, generation: generation) }
                        )
                        guard version == sessionVersion, generation == accountGeneration else { return resolved }
                        resolved.append(feedID)
                    case .notModified(let metadata):
                        try await libraryStore.commitFeedNotModified(
                            feedID: feedID, metadata: metadata,
                            expectedGeneration: generation,
                            validating: { try self.validateFeedSession(version: version, generation: generation) }
                        )
                        guard version == sessionVersion, generation == accountGeneration else { return resolved }
                        resolved.append(feedID)
                    case .failure(_, let metadata):
                        if let retryAfter = metadata?.retryAfter {
                            try await libraryStore.commitFeedRetryAfter(
                                feedID: feedID, retryAfter: retryAfter,
                                expectedGeneration: generation,
                                validating: { try self.validateFeedSession(version: version, generation: generation) }
                            )
                        }
                    case nil:
                        break
                    }
                } catch is CancellationError {
                    return resolved
                } catch {
                    guard version == sessionVersion, generation == accountGeneration else { return resolved }
                    errorMessage = message(for: error)
                }
                await Task.yield()
            }
        }
        return resolved
    }

    private func scheduleHydratedFeedBackfill(
        _ feedIDs: [FeedID],
        version: Int,
        generation: UUID
    ) async throws {
        let context = try syncContext()
        guard context.version == version, context.generation == generation else {
            throw CancellationError()
        }
        await submitPlayback(.backfill(Set(feedIDs)))
        try await checkSyncContext(context)
    }

    private func backfillHydratedFeeds(
        _ feedIDs: [FeedID],
        version: Int,
        generation: UUID
    ) async throws {
        let context = try syncContext()
        guard context.version == version, context.generation == generation else {
            throw CancellationError()
        }
        if context.capabilities.kind == .nextcloud {
            try await pullPlaybackFromServer(.full, backfillFeedIDs: Set(feedIDs))
            return
        }
        let cursors = try await libraryStore.podcastActionCursors()
        for feedID in Set(feedIDs) {
            guard let podcast = libraryStore.podcast(feedID: feedID) else { continue }
            let cursor = cursors.first { $0.generation == generation && $0.feedID == feedID }?.cursor ?? 0
            let result = try await context.transport.pullEpisodeActions(
                query: .podcast(url: podcast.requestedURL.absoluteString, since: cursor)
            )
            try await checkSyncContext(context)
            try await libraryStore.commitRemotePodcastActions(
                result.actions,
                feedID: feedID,
                cursor: result.serverTimestamp ?? cursor,
                pulledAt: now(),
                activeEpisodeID: playbackController?.activeEpisodeID,
                expectedGeneration: context.generation,
                validating: { try self.validateSyncContext(context) }
            )
        }
    }

    private func playbackQuery(
        account: SyncAccountSnapshot,
        forceFull: Bool,
        allowInitialFull: Bool
    ) -> GPodderEpisodeActionQuery {
        guard capabilities?.kind == .nextcloud else {
            return forceFull ? .full : .incremental(since: account.actionCursor)
        }
        let fullIsDue = account.lastFullActionPull.map { now().timeIntervalSince($0) >= 86_400 }
            ?? allowInitialFull
        return forceFull || fullIsDue ? .full : .incremental(since: account.actionCursor)
    }

    private struct SyncContext {
        let transport: any GPodderTransport
        let capabilities: GPodderServerCapabilities
        let generation: UUID
        let version: Int
    }
    private func syncContext() throws -> SyncContext {
        try Task.checkCancellation()
        guard isConnected,
              let transport,
              let capabilities,
              let accountGeneration
        else { throw GPodderSyncError.notConnected }
        return SyncContext(
            transport: transport,
            capabilities: capabilities,
            generation: accountGeneration,
            version: sessionVersion
        )
    }

    private func validateFeedSession(version: Int, generation: UUID) throws {
        try Task.checkCancellation()
        guard version == sessionVersion, generation == accountGeneration else {
            throw CancellationError()
        }
    }

    private func validateSyncContext(_ context: SyncContext) throws {
        try Task.checkCancellation()
        guard context.version == sessionVersion,
              context.generation == accountGeneration
        else { throw CancellationError() }
    }

    private func checkSyncContext(_ context: SyncContext) async throws {
        try validateSyncContext(context)
        guard try await libraryStore.syncAccount()?.generation == context.generation else {
            throw CancellationError()
        }
        try validateSyncContext(context)
    }

    private func requireAccount(generation: UUID? = nil) async throws -> SyncAccountSnapshot {
        guard let account = try await libraryStore.syncAccount(),
              generation == nil || account.generation == generation
        else { throw CancellationError() }
        return account
    }

    private func recordSyncSuccess(context: SyncContext) async {
        let date = now()
        do {
            try await libraryStore.markSyncSuccessful(
                at: date,
                expectedGeneration: context.generation,
                validating: { try self.validateSyncContext(context) }
            )
            try validateSyncContext(context)
            lastSuccessfulSync = date
            errorMessage = nil
        } catch is CancellationError {
        } catch {
            guard context.version == sessionVersion else { return }
            errorMessage = message(for: error)
        }
    }

    private func beginConnection() -> (version: Int, previous: Task<Void, Never>?) {
        sessionVersion += 1
        let previous = connectionTask
        previous?.cancel()
        isConnecting = true
        return (sessionVersion, previous)
    }

    private func finishConnection(version: Int) {
        guard version == sessionVersion else { return }
        connectionTask = nil
        isConnecting = false
    }

    private func checkConnection(_ version: Int) throws {
        try Task.checkCancellation()
        guard version == sessionVersion else { throw CancellationError() }
    }

    private static func mergingSubscriptionSnapshot(
        _ snapshot: GPodderSubscriptionPullResult,
        delta: GPodderSubscriptionPullResult
    ) -> GPodderSubscriptionPullResult {
        func normalized(_ values: [String]) -> Set<String> {
            Set(values.compactMap { FeedURLNormalizer.normalize($0)?.absoluteString })
        }

        let removed = normalized(snapshot.remove + delta.remove)
        var additions = normalized(snapshot.add)
        additions.subtract(removed)
        additions.formUnion(normalized(delta.add).subtracting(removed))
        return GPodderSubscriptionPullResult(add: additions.sorted(), remove: [], timestamp: delta.timestamp)
    }

    private func candidateConfiguration(
        serverURL: URL,
        username: String,
        deviceID: String? = nil
    ) throws -> GPodderConfiguration {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, let serverURL = FeedURLNormalizer.normalize(serverURL) else {
            throw GPodderError.invalidServerURL
        }
        return GPodderConfiguration(
            serverURL: serverURL,
            username: username,
            deviceID: deviceID ?? UUID().uuidString.lowercased()
        )
    }

    private func clearConnection() {
        configuration = nil
        transport = nil
        capabilities = nil
        accountGeneration = nil
        lastSuccessfulSync = nil
        isConnected = false
    }

    private func recoverCredentialRollbackFailure() async -> GPodderSyncError {
        sessionVersion += 1
        let recoveryVersion = sessionVersion
        isConnecting = false
        let accountRemoved: Bool
        do {
            try await libraryStore.removeSyncAccount()
            accountRemoved = true
        } catch {
            accountRemoved = false
        }
        let credentialsRemoved: Bool
        do {
            try await stateStore.removeCredentials()
            credentialsRemoved = true
        } catch {
            credentialsRemoved = false
        }
        guard recoveryVersion == sessionVersion else { return .credentialStateInconsistent }
        clearConnection()
        let error: GPodderSyncError
        switch (accountRemoved, credentialsRemoved) {
        case (true, true):
            error = .credentialsCleared
        case (false, true):
            error = .credentialsClearedAccountRetained
        default:
            error = .credentialStateInconsistent
        }
        errorMessage = error.errorDescription
        return error
    }
    nonisolated private static func normalizedSecret(_ secret: String) -> String {
        secret.trimmingCharacters(in: .newlines)
    }

    private func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Sync failed"
    }
}

private enum GPodderSyncError: LocalizedError {
    case notConnected
    case credentialsCleared
    case credentialsClearedAccountRetained
    case credentialStateInconsistent

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Not connected"
        case .credentialsCleared:
            "CRITICAL: Could not restore sync credentials; account and saved credentials were cleared."
        case .credentialsClearedAccountRetained:
            "CRITICAL: Could not restore sync credentials; credentials were cleared but the old account could not be removed."
        case .credentialStateInconsistent:
            "CRITICAL: Credential rollback failed and account or Keychain cleanup also failed. Do not sync until repaired."
        }
    }
}
