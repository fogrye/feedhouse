import Foundation
import CryptoKit
import Observation
import FeedHouseCore

protocol GPodderTransport: ProxyQueueTransport {
    func testConnection() async throws -> GPodderServerKind
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult
    func pullSubscriptions(since: Int) async throws -> GPodderSubscriptionPullResult
    func pushSubscriptions(body: Data) async throws -> GPodderSubscriptionPushResult
    func pullEpisodeActions(query: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult
    func pushEpisodeActions(body: Data) async throws -> GPodderEpisodeActionPushResult
    func feedhouseInfo() async throws -> FeedHouseServerInfo?
    func feedhouseUpdates(since: Int) async throws -> FeedHouseUpdates
    func feedhouseSearch(source: String, query: String) async throws -> [DirectoryPodcast]
    func feedhousePriority(_ episodes: [ProxyPriorityEpisode]) async throws
    func feedhouseMismatch(_ report: ProxyMismatchReport) async throws
    func logout() async
}
extension GPodderClient: GPodderTransport {}

typealias GPodderTransportFactory = @Sendable (
    GPodderConfiguration, String, GPodderServerKind?
) -> any GPodderTransport
typealias GPodderClock = @Sendable () -> Date

@MainActor
@Observable
final class GPodderSyncService {
    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let stateStore: GPodderStateStore
    @ObservationIgnored private let transportFactory: GPodderTransportFactory
    @ObservationIgnored private let now: GPodderClock
    @ObservationIgnored private var transport: (any GPodderTransport)?
    @ObservationIgnored private var capabilities: GPodderServerKind?
    private var accountGeneration: UUID?
    @ObservationIgnored private var accountOperation: Task<Void, Never>?
    @ObservationIgnored private var pump: Task<SyncExchangeOutcome, Never>?
    @ObservationIgnored private var pumpID: UUID?
    @ObservationIgnored private var pendingRequests: [SyncExchangeRequest] = []
    @ObservationIgnored private var generationRevision = 0
    @ObservationIgnored private let playbackController: PlaybackController

    private(set) var configuration: GPodderConfiguration?
    private(set) var lastSuccessfulSync: Date?
    private(set) var isConfigured = false
    private(set) var isConnecting = false
    private(set) var isSyncingSubscriptions = false
    private(set) var isSyncingPlayback = false
    private(set) var errorMessage: String?
    /// Set when the server identified itself as a FeedHouse proxy; nil for any other server.
    private(set) var feedHouseServer: FeedHouseServerInfo?
    @ObservationIgnored private var priorityTask: Task<Void, Never>?
    @ObservationIgnored private var priorityObservation: Int?
    @ObservationIgnored private var priorityEpoch = 0
    @ObservationIgnored private var isPostingPriority = false
    /// Mismatches already reported or being reported this launch, by account, episode and observed size.
    @ObservationIgnored private var reportedMismatches: Set<String> = []
    @ObservationIgnored private var skipNextInfoCheck = false
    @ObservationIgnored private let priorityDebounce: Duration
    /// Up Next with the FeedHouse server's web player; it takes the priority post's place where the server has it.
    @ObservationIgnored let queueSync: ProxyQueueSync

    init(
        libraryStore: LibraryStore,
        playbackController: PlaybackController,
        stateStore: GPodderStateStore = GPodderStateStore(),
        transportFactory: @escaping GPodderTransportFactory = { configuration, secret, persisted in
            GPodderClient(configuration: configuration, password: secret, persistedCapabilities: persisted)
        },
        now: @escaping GPodderClock = Date.init,
        priorityDebounce: Duration = .seconds(30)
    ) {
        self.libraryStore = libraryStore
        self.playbackController = playbackController
        self.stateStore = stateStore
        self.transportFactory = transportFactory
        self.now = now
        self.priorityDebounce = priorityDebounce
        queueSync = ProxyQueueSync(library: libraryStore, controller: playbackController, stateStore: stateStore)
    }

#if DEBUG
    convenience init(
        fixtureConfiguration: GPodderConfiguration,
        lastSuccessfulSync: Date,
        libraryStore: LibraryStore,
        playbackController: PlaybackController,
        stateStore: GPodderStateStore
    ) {
        self.init(libraryStore: libraryStore, playbackController: playbackController, stateStore: stateStore)
        configuration = fixtureConfiguration
        self.lastSuccessfulSync = lastSuccessfulSync
        isConfigured = true
    }
#endif


    func restore() async {
        await serializeAccountOperation { service in
            do {
                if try await service.libraryStore.syncAccount() == nil {
                    try await service.libraryStore.importLegacySyncState(from: service.stateStore)
                }
                guard var account = try await service.libraryStore.syncAccount() else {
                    service.clearAccount()
                    try await service.stateStore.cleanupCredentials(keeping: nil)
                    service.errorMessage = nil
                    await service.stateStore.clearProxyState()
                    return
                }
                await service.stateStore.rememberDeviceIDIfMissing(account.deviceID)
                let config = GPodderConfiguration(
                    serverURL: account.serverURL, username: account.username, deviceID: account.deviceID
                )
                service.configuration = config
                service.accountGeneration = account.generation
                service.isConfigured = true
                service.lastSuccessfulSync = account.lastSuccessfulSync
                if account.credentialKey == nil,
                   let staged = try await service.stateStore.migrateLegacyCredential(for: account) {
                    try await service.libraryStore.setCredentialKey(staged, expectedGeneration: account.generation)
                    account = try await service.libraryStore.syncAccount() ?? account
                }
                let credential = try await service.stateStore.credential(for: account)
                if let credential {
                    try? await service.stateStore.finishCredentialMigration(for: account)
                    let known = account.serverKindRaw.flatMap(GPodderServerKind.init(rawValue:))
                    service.capabilities = known
                    service.transport = service.transportFactory(config, credential, known)
                    service.applyServerInfo(await service.stateStore.proxyState(for: account.generation).info)
                    service.errorMessage = known == nil ? "Run Full Repair to finish setup" : nil
                } else {
                    service.transport = nil
                    service.capabilities = nil
                    service.errorMessage = "Sign-in details unavailable"
                }
                try await service.stateStore.cleanupCredentials(keeping: account.credentialKey)
            } catch {
                // A locked Keychain or interrupted migration cannot erase a durable account.
                service.errorMessage = service.message(for: error)
            }
        }
    }

    func testConnection(serverURL: URL, username: String, secret: String) async {
        do {
            let candidate = try candidateConfiguration(serverURL: serverURL, username: username)
            _ = try await transportFactory(candidate, Self.normalizedSecret(secret), nil).testConnection()
            errorMessage = nil
        } catch {
            errorMessage = message(for: error)
        }
    }

    func connect(serverURL: URL, username: String, secret: String) async {
        await serializeAccountOperation { service in
            service.isConnecting = true
            defer { service.isConnecting = false }
            var stagedCredential: String?
            var didCommit = false
            do {
                let candidate = try service.candidateConfiguration(
                    serverURL: serverURL, username: username,
                    deviceID: try await service.stateStore.candidateDeviceID()
                )
                let candidateTransport = service.transportFactory(candidate, Self.normalizedSecret(secret), nil)
                let capability = try await candidateTransport.testConnection()
                var proxyInfo: FeedHouseServerInfo?
                var fetchedInfo = false
                do {
                    proxyInfo = try await candidateTransport.feedhouseInfo()
                    fetchedInfo = true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {}
                let current = try await candidateTransport.pullCurrentSubscriptions()
                let subscriptions: GPodderSubscriptionPullResult
                if capability == .standard {
                    let delta = try await candidateTransport.pullSubscriptions(since: 0)
                    subscriptions = Self.merge(current, delta: delta)
                } else {
                    subscriptions = current
                }
                let actions = try await candidateTransport.pullEpisodeActions(query: .full)
                let generation = UUID()
                stagedCredential = try await service.stateStore.stageCredential(
                    generation: generation, configuration: candidate, secret: Self.normalizedSecret(secret)
                )
                await service.cancelSync()
                let formerKey = try await service.libraryStore.syncAccount()?.credentialKey
                let account = try await service.libraryStore.commitSyncBaseline(
                    configuration: candidate, generation: generation,
                    credentialKey: stagedCredential!, serverKindRaw: capability.rawValue,
                    actionCursorSupported: actions.serverTimestamp != nil,
                    subscriptions: subscriptions, actions: actions,
                    activeEpisodeID: service.playbackController.activeEpisodeID, at: service.now()
                )
                didCommit = true
                service.generationRevision &+= 1
                service.configuration = candidate
                service.transport = candidateTransport
                service.capabilities = capability
                service.accountGeneration = account.generation
                service.lastSuccessfulSync = account.lastSuccessfulSync
                service.isConfigured = true
                service.feedHouseServer = nil
                service.queueSync.disconnect()
                if fetchedInfo {
                    service.skipNextInfoCheck = true
                    await service.storeServerInfo(proxyInfo, generation: account.generation)
                }
                service.errorMessage = nil
                try? await service.stateStore.finishCredentialMigration(for: account)
                if let formerKey { try? await service.stateStore.removeCredential(for: formerKey) }
                try? await service.stateStore.cleanupCredentials(keeping: stagedCredential)
                await service.syncNow()
            } catch {
                if !didCommit, let stagedCredential {
                    try? await service.stateStore.removeCredential(for: stagedCredential)
                }
                service.errorMessage = service.message(for: error)
            }
        }
    }

    func disconnect() async {
        await serializeAccountOperation { service in
            // A poll after the sign-out would sign in again.
            service.queueSync.disconnect()
            await service.cancelSync()
            if let transport = service.transport {
                await Self.bestEffortLogout(transport)
            }
            do {
                let oldKey = try await service.libraryStore.syncAccount()?.credentialKey
                try await service.libraryStore.removeSyncAccount()
                service.generationRevision &+= 1
                service.clearAccount()
                if let oldKey { try? await service.stateStore.removeCredential(for: oldKey) }
                try? await service.stateStore.cleanupCredentials(keeping: nil)
                await service.stateStore.clearProxyState()
                service.errorMessage = nil
            } catch {
                service.errorMessage = service.message(for: error)
            }
        }
    }

    private static func bestEffortLogout(_ transport: any GPodderTransport) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await transport.logout() }
            group.addTask { try? await Task.sleep(for: .seconds(5)) }
            _ = await group.next()
            group.cancelAll()
        }
    }

    func syncNow() async {
        guard let account = try? await libraryStore.syncAccount() else { return }
        _ = await exchange(request: SyncExchangeRequest(
            generation: account.generation, kind: .incremental,
            dueDomains: [.subscriptions, .playback], deadline: now().addingTimeInterval(60),
            requestTimeout: 20, manual: true
        ))
    }

    func repairNow() async {
        guard let account = try? await libraryStore.syncAccount() else { return }
        _ = await exchange(request: SyncExchangeRequest(
            generation: account.generation, kind: .full,
            dueDomains: [.subscriptions, .playback], deadline: now().addingTimeInterval(120),
            requestTimeout: 60, manual: true
        ))
    }

    func exchange(request: SyncExchangeRequest) async -> SyncExchangeOutcome {
        guard isConfigured, request.generation == nil || request.generation == accountGeneration else {
            return SyncExchangeOutcome(completedDomains: [], didCompleteFullRepair: false)
        }
        pendingRequests.append(request)
        if pump == nil {
            pumpID = UUID()
            pump = Task { @MainActor [weak self] in
                guard let self else {
                    return SyncExchangeOutcome(completedDomains: [], didCompleteFullRepair: false)
                }
                return await self.runPump()
            }
        }
        return await pump!.value
    }

    func cancelSync() async {
        pendingRequests.removeAll()
        let running = pump
        let id = pumpID
        running?.cancel()
        queueSync.cancel()
        _ = await running?.value
        if pumpID == id { pump = nil; pumpID = nil }
        isSyncingSubscriptions = false
        isSyncingPlayback = false
    }

    private func runPump() async -> SyncExchangeOutcome {
        var completed = Set<GPodderSyncDomain>()
        var repaired = false
        var infoChecked = false
        while !pendingRequests.isEmpty && !Task.isCancelled {
            let request = pendingRequests.removeFirst()
            guard let account = try? await libraryStore.syncAccount(),
                  account.generation == accountGeneration,
                  request.generation == nil || request.generation == account.generation
            else { continue }
            let isWholeExchange = !request.listeningOnly
            if isWholeExchange, !infoChecked, let transport {
                infoChecked = true
                if skipNextInfoCheck {
                    skipNextInfoCheck = false
                } else {
                    await refreshServerInfo(generation: account.generation, transport: transport)
                }
            }
            let domains = request.dueDomains
            let ordered: [GPodderSyncDomain] = account.nextExchangeDomainRaw == GPodderSyncDomain.playback.rawValue
                ? [.playback, .subscriptions] : [.subscriptions, .playback]
            try? await libraryStore.advanceExchangeDomain(expectedGeneration: account.generation)
            var pulled = Set<GPodderSyncDomain>()
            var imported = Set<GPodderSyncDomain>()
            for domain in ordered where domains.contains(domain) {
                guard !Task.isCancelled, now() < request.deadline else { break }
                if let status = try? await libraryStore.syncDomainStatuses().first(where: { $0.domain == domain }) {
                    if status.errorCode == "retryAfter", status.retryAt.map({ $0 > now() }) == true {
                        continue
                    }
                    if !request.manual && (status.errorCode == "authentication"
                        || status.retryAt.map({ $0 > now() }) == true) {
                        continue
                    }
                }
                do {
                    if try await pull(domain: domain, request: request, account: account) {
                        imported.insert(domain)
                    }
                    pulled.insert(domain)
                } catch is CancellationError {
                    break
                } catch {
                    await recordFailure(error, domain: domain, generation: account.generation)
                }
            }
            if isWholeExchange, !Task.isCancelled, now() < request.deadline, let transport {
                await pullProxyUpdates(account: account, transport: transport, manual: request.manual)
                await postPriority()
            }
            if request.kind == .full, imported == Set([.subscriptions, .playback]) {
                do {
                    try await libraryStore.finishFullRepair(at: now(), expectedGeneration: account.generation)
                    repaired = true
                } catch {
                    errorMessage = message(for: error)
                }
            }
            // Pull both due domains before any bulk upload. A failed pull cannot authorize a push.
            for domain in ordered where pulled.contains(domain) {
                guard !Task.isCancelled, now() < request.deadline else { break }
                do {
                    try await upload(domain: domain, request: request, account: account)
                    if imported.contains(domain) {
                        completed.insert(domain)
                        try await libraryStore.recordSyncDomainResult(
                            domain: domain, at: now(), errorCode: nil, errorMessage: nil,
                            retryAt: nil, expectedGeneration: account.generation
                        )
                    }
                } catch is CancellationError {
                    break
                } catch {
                    await recordFailure(error, domain: domain, generation: account.generation)
                }
            }
            // Last: a short background grant is for the listening progress first.
            if isWholeExchange, !Task.isCancelled, now() < request.deadline {
                await queueSync.sync(manual: request.manual)
            }
            Diagnostics.log(.sync, "\(request.kind)\(request.manual ? " (manual)" : "") exchange: "
                + "requested \(Self.names(domains)) · imported \(Self.names(imported)) · completed \(Self.names(completed.intersection(domains)))")
            if let statuses = try? await libraryStore.syncDomainStatuses() {
                let times = statuses.compactMap(\.lastSuccessfulAt)
                lastSuccessfulSync = times.count == 2 ? times.min() : nil
                if statuses.count == 2 && statuses.allSatisfy({ $0.errorCode == nil }) {
                    errorMessage = nil
                }
            }
        }
        pump = nil
        pumpID = nil
        return SyncExchangeOutcome(completedDomains: completed, didCompleteFullRepair: repaired)
    }

    private func recordFailure(_ error: Error, domain: GPodderSyncDomain, generation: UUID) async {
        let failureCount = ((try? await libraryStore.syncDomainStatuses())?
            .first { $0.domain == domain }?.failureCount ?? 0) + 1
        let backoff = min(3_600.0, 60.0 * pow(2.0, Double(min(6, failureCount - 1))))
        let serverRetry: Date?
        if case .retryAfter(_, let date) = error as? GPodderError {
            serverRetry = date
        } else {
            serverRetry = nil
        }
        let isAuthenticationFailure = (error as? GPodderError) == .authentication
        let retryAt = isAuthenticationFailure ? Date.distantFuture
            : max(now().addingTimeInterval(backoff), serverRetry ?? .distantPast)
        try? await libraryStore.recordSyncDomainResult(
            domain: domain, at: now(),
            errorCode: isAuthenticationFailure ? "authentication"
                : (serverRetry == nil ? String(describing: type(of: error)) : "retryAfter"),
            errorMessage: message(for: error), retryAt: retryAt,
            expectedGeneration: generation
        )
        errorMessage = message(for: error)
        Diagnostics.log(.sync, "\(domain.rawValue) failed (\(message(for: error))), "
            + "retry \(retryAt == .distantFuture ? "after sign-in" : retryAt.formatted(date: .omitted, time: .shortened))")
    }

    private static func names(_ domains: Set<GPodderSyncDomain>) -> String {
        domains.isEmpty ? "none" : domains.map(\.rawValue).sorted().joined(separator: "+")
    }

    private func pull(
        domain: GPodderSyncDomain, request: SyncExchangeRequest, account: SyncAccountSnapshot
    ) async throws -> Bool {
        try Task.checkCancellation()
        guard now() < request.deadline else { throw SyncFailure.timedOut }
        guard let transport else { throw SyncFailure.protocolRepairNeeded }
        if capabilities == nil {
            guard request.kind == .full else { throw SyncFailure.protocolRepairNeeded }
            let detected = try await limited(deadline: request.deadline, timeout: request.requestTimeout) {
                try await transport.testConnection()
            }
            try await libraryStore.updateSyncAccountCapabilities(
                serverKindRaw: detected.rawValue,
                actionCursorSupported: nil,
                expectedGeneration: account.generation
            )
            capabilities = detected
        }
        guard let capabilities else { throw SyncFailure.protocolRepairNeeded }
        let generation = account.generation
        let full = request.kind == .full
        let revision = generationRevision
        var imported = true
        switch domain {
        case .subscriptions:
            isSyncingSubscriptions = true
            defer { isSyncingSubscriptions = false }
            let result: GPodderSubscriptionPullResult
            if full {
                let snapshot = try await limited(
                    deadline: request.deadline, timeout: request.requestTimeout
                ) { try await transport.pullCurrentSubscriptions() }
                if capabilities == .standard {
                    let delta = try await limited(
                        deadline: request.deadline, timeout: request.requestTimeout
                    ) { try await transport.pullSubscriptions(since: 0) }
                    result = Self.merge(snapshot, delta: delta)
                } else {
                    result = snapshot
                }
            } else {
                result = try await limited(deadline: request.deadline, timeout: request.requestTimeout) {
                    try await transport.pullSubscriptions(since: max(0, account.subscriptionCursor - 1))
                }
            }
            try validate(generation: generation, revision: revision)
            _ = try await libraryStore.commitRemoteSubscriptions(
                additions: result.add.compactMap(URL.init(string:)),
                removals: result.remove.compactMap(URL.init(string:)),
                cursor: result.timestamp, pulledAt: now(), isFullPull: full,
                expectedGeneration: generation
            )
        case .playback:
            try await playbackController.flushPersistence()
            isSyncingPlayback = true
            defer { isSyncingPlayback = false }
            let query: GPodderEpisodeActionQuery = full ? .full
                : .incremental(since: max(0, account.actionCursor - 1))
            if !full, account.actionCursorSupported == false {
                // A cursorless server can upload locally, but import awaits powered repair.
                imported = false
                break
            }
            let result = try await limited(deadline: request.deadline, timeout: request.requestTimeout) {
                try await transport.pullEpisodeActions(query: query)
            }
            try validate(generation: generation, revision: revision)
            try await libraryStore.commitRemoteEpisodeActions(
                result.actions, cursor: result.serverTimestamp,
                responseServerTime: result.responseServerTime, pulledAt: now(),
                isFullPull: full, activeEpisodeID: playbackController.activeEpisodeID,
                expectedGeneration: generation
            )
            await playbackController.carryOverListening()
        }
        return imported
    }

    private func upload(
        domain: GPodderSyncDomain, request: SyncExchangeRequest, account: SyncAccountSnapshot
    ) async throws {
        try Task.checkCancellation()
        guard now() < request.deadline else { throw SyncFailure.timedOut }
        guard let transport, let capabilities else { throw SyncFailure.protocolRepairNeeded }
        switch domain {
        case .subscriptions: isSyncingSubscriptions = true
        case .playback: isSyncingPlayback = true
        }
        defer {
            switch domain {
            case .subscriptions: isSyncingSubscriptions = false
            case .playback: isSyncingPlayback = false
            }
        }
        let generation = account.generation
        let full = request.kind == .full
        let revision = generationRevision
        if domain == .playback { try await playbackController.flushPersistence() }
        let batches = try await libraryStore.syncBatches(expectedGeneration: generation)
        let uncertain = batches.filter { $0.domain == domain && $0.state == .uncertain }
        if !uncertain.isEmpty && (capabilities == .nextcloud || account.actionCursorSupported == false)
            && !full {
            throw SyncFailure.fullRepairRequired
        }
        for batch in uncertain {
            try validate(generation: generation, revision: revision)
            if let surviving = try await libraryStore.reconcileSyncBatch(
                batchID: batch.id, expectedGeneration: generation
            ) {
                try await send(
                    surviving, through: transport, domain: domain,
                    request: request, generation: generation, revision: revision
                )
            }
        }
        let limit = full ? Int.max : 2
        for _ in 0..<limit {
            try validate(generation: generation, revision: revision)
            guard now() < request.deadline else { break }
            guard let batch = try await libraryStore.captureSyncBatch(
                domain: domain, limit: 100, expectedGeneration: generation
            ) else { break }
            try await send(
                batch, through: transport, domain: domain,
                request: request, generation: generation, revision: revision
            )
        }
    }

    private func send(
        _ batch: SyncCapturedBatch,
        through transport: any GPodderTransport,
        domain: GPodderSyncDomain,
        request: SyncExchangeRequest,
        generation: UUID,
        revision: Int
    ) async throws {
        guard !Task.isCancelled else {
            try await libraryStore.releaseSyncBatch(batchID: batch.id, expectedGeneration: generation)
            throw CancellationError()
        }
        guard now() < request.deadline else {
            try await libraryStore.releaseSyncBatch(batchID: batch.id, expectedGeneration: generation)
            throw SyncFailure.timedOut
        }
        do {
            let rewrites: [GPodderURLRewrite]
            switch domain {
            case .subscriptions:
                let result = try await limited(deadline: request.deadline, timeout: request.requestTimeout) {
                    try await transport.pushSubscriptions(body: batch.body)
                }
                rewrites = result.rewrites
            case .playback:
                let result = try await limited(deadline: request.deadline, timeout: request.requestTimeout) {
                    try await transport.pushEpisodeActions(body: batch.body)
                }
                rewrites = result.rewrites
            }
            try validate(generation: generation, revision: revision)
            let rewriteMap = Dictionary(
                rewrites.map { ($0.oldURL, $0.newURL) }, uniquingKeysWith: { _, new in new }
            )
            try await libraryStore.acknowledgeSyncBatch(
                batchID: batch.id, rewrites: rewriteMap, expectedGeneration: generation
            )
        } catch {
            try? await libraryStore.markSyncBatchUncertain(
                batchID: batch.id, expectedGeneration: generation
            )
            throw error
        }
    }

    private func limited<Value: Sendable>(
        deadline: Date, timeout: TimeInterval,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let available = min(timeout, deadline.timeIntervalSince(now()))
        try Task.checkCancellation()
        guard available > 0 else { throw SyncFailure.timedOut }
        return try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(available))
                throw SyncFailure.timedOut
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    private func validate(generation: UUID, revision: Int) throws {
        try Task.checkCancellation()
        guard generation == accountGeneration, revision == generationRevision else {
            throw CancellationError()
        }
    }

    private func serializeAccountOperation(_ operation: @escaping @MainActor (GPodderSyncService) async -> Void) async {
        let predecessor = accountOperation
        let task = Task { @MainActor [weak self] in
            await predecessor?.value
            guard let self else { return }
            await operation(self)
        }
        accountOperation = task
        await task.value
    }

    private static func merge(
        _ snapshot: GPodderSubscriptionPullResult, delta: GPodderSubscriptionPullResult
    ) -> GPodderSubscriptionPullResult {
        var urls = Set(snapshot.add)
        urls.formUnion(delta.add)
        urls.subtract(delta.remove)
        return GPodderSubscriptionPullResult(add: urls.sorted(), remove: [], timestamp: delta.timestamp)
    }

    private func candidateConfiguration(
        serverURL: URL, username: String, deviceID: String? = nil
    ) throws -> GPodderConfiguration {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, let url = FeedURLNormalizer.normalize(serverURL),
              url.user == nil, url.password == nil else { throw GPodderError.invalidServerURL }
        return GPodderConfiguration(
            serverURL: url, username: username, deviceID: deviceID ?? UUID().uuidString.lowercased()
        )
    }

    private func clearAccount() {
        configuration = nil
        accountGeneration = nil
        transport = nil
        capabilities = nil
        lastSuccessfulSync = nil
        isConfigured = false
        feedHouseServer = nil
        priorityObservation = nil
        priorityTask?.cancel()
        priorityTask = nil
        queueSync.disconnect()
    }

    // MARK: FeedHouse proxy

    /// The proxy's own catalogues; empty unless an account is connected to a server that can search them.
    var searchSources: [ProxySearchSource] {
        guard isConfigured, let feedHouseServer, feedHouseServer.supports("search") else { return [] }
        return feedHouseServer.sources
    }

    var searchAccount: UUID? { accountGeneration }

    /// One attempt: a refused sign-in is the caller's failure, never retried here.
    func search(source: String, query: String) async throws -> [DirectoryPodcast] {
        guard let transport else { throw GPodderError.authentication }
        return try await transport.feedhouseSearch(source: source, query: query)
    }

    /// Asks the server whether it is a FeedHouse proxy. A failure keeps what was known; it never fails a sync.
    private func refreshServerInfo(generation: UUID, transport: any GPodderTransport) async {
        let info: FeedHouseServerInfo?
        do { info = try await transport.feedhouseInfo() } catch { return }
        await storeServerInfo(info, generation: generation)
    }

    private func storeServerInfo(_ info: FeedHouseServerInfo?, generation: UUID) async {
        guard accountGeneration == generation else { return }
        var state = await stateStore.proxyState(for: generation)
        if state.info != info {
            state.info = info
            if info == nil {
                state.updatesCursor = nil
                state.updatesFailureCount = 0
                state.updatesRetryAt = nil
                state.postedDigest = nil
            }
            await stateStore.saveProxyState(state)
        }
        applyServerInfo(info)
    }

    private func applyServerInfo(_ info: FeedHouseServerInfo?) {
        if feedHouseServer != info { feedHouseServer = info }
        if info?.supports("queue") == true, let transport, let configuration, let accountGeneration {
            queueSync.connect(transport, device: configuration.deviceID, generation: accountGeneration,
                              syncsGroups: info?.supports("groups") == true)
        } else {
            queueSync.disconnect()
        }
        if postsPriority {
            guard priorityObservation == nil else { return }
            priorityEpoch &+= 1
            priorityObservation = priorityEpoch
            observeUpNext(epoch: priorityEpoch)
        } else {
            priorityObservation = nil
            priorityTask?.cancel()
            priorityTask = nil
        }
    }

    /// Applies the artifacts the proxy finished since the last pass. Its own back-off record; never a sync domain.
    private func pullProxyUpdates(account: SyncAccountSnapshot, transport: any GPodderTransport, manual: Bool) async {
        guard feedHouseServer?.supports("updates") == true else { return }
        var state = await stateStore.proxyState(for: account.generation)
        if !manual, let retryAt = state.updatesRetryAt, retryAt > now() { return }
        do {
            // Never negative before subtracting: a server's lowest number would overflow.
            let since = max(1, state.updatesCursor ?? 0) - 1
            let updates = try await transport.feedhouseUpdates(since: since)
            try await libraryStore.applyProxyArtifacts(updates.episodes)
            guard accountGeneration == account.generation else { return }
            state = await stateStore.proxyState(for: account.generation)
            state.updatesCursor = max(0, updates.timestamp)
            state.updatesFailureCount = 0
            state.updatesRetryAt = nil
            await stateStore.saveProxyState(state)
        } catch is CancellationError {
            return
        } catch {
            guard accountGeneration == account.generation else { return }
            state = await stateStore.proxyState(for: account.generation)
            state.updatesFailureCount += 1
            let backoff = min(3_600.0, 60.0 * pow(2.0, Double(min(6, state.updatesFailureCount - 1))))
            var retryAt = now().addingTimeInterval(backoff)
            if case .retryAfter(_, let date) = error as? GPodderError { retryAt = max(retryAt, date) }
            state.updatesRetryAt = retryAt
            await stateStore.saveProxyState(state)
        }
    }

    /// The first ten rows of Up Next as the proxy wants them.
    private func priorityRows() -> [ProxyPriorityEpisode] {
        var rows: [ProxyPriorityEpisode] = []
        for id in libraryStore.session.queue {
            guard rows.count < Self.priorityLimit else { break }
            guard let podcast = libraryStore.podcast(feedID: id.feedID),
                  let episode = libraryStore.episode(id: id),
                  let enclosure = ProxiedFeedURL.rebased(episode.enclosureURL, onto: podcast.effectiveURL)
            else { continue }
            rows.append(ProxyPriorityEpisode(
                feed: podcast.effectiveURL.absoluteString, guid: id.guid,
                enclosure: enclosure.absoluteString
            ))
        }
        return rows
    }

    /// Tells a FeedHouse proxy that the audio an episode played was not the file it timed the episode's artifacts on.
    /// Once per episode and observed size per launch; never waits for the answer and never fails playback. Sent to
    /// any FeedHouse proxy rather than only to one that lists a `mismatch` capability: one without the route answers
    /// 404, which is dropped.
    func reportTimelineMismatch(_ mismatch: TimelineMismatch) {
        guard let transport, let generation = accountGeneration, feedHouseServer != nil,
              let podcast = libraryStore.podcast(feedID: mismatch.episodeID.feedID),
              let episode = libraryStore.episode(id: mismatch.episodeID),
              let enclosure = ProxiedFeedURL.rebased(episode.enclosureURL, onto: podcast.effectiveURL)
        else { return }
        let key = "\(generation.uuidString)|\(mismatch.episodeID.feedID.rawValue)|\(mismatch.episodeID.guid)|\(mismatch.size)"
        guard reportedMismatches.insert(key).inserted else { return }
        let report = ProxyMismatchReport(
            feed: podcast.effectiveURL.absoluteString, guid: mismatch.episodeID.guid,
            enclosure: enclosure.absoluteString, size: mismatch.size,
            // The proxy's own audio is named by the enclosure; this copy can carry an earlier account's token.
            source: mismatch.source, url: mismatch.url.flatMap { ProxiedFeedURL.carriesToken($0) ? nil : $0.absoluteString }
        )
        Task { @MainActor [weak self] in
            do {
                try await transport.feedhouseMismatch(report)
            } catch {
                // A network failure is retried by the next play of the episode.
                self?.reportedMismatches.remove(key)
            }
        }
    }

    private static let priorityLimit = 10

    /// The queue snapshot carries the same rows, so a server that takes it isn't told twice.
    private var postsPriority: Bool {
        guard let feedHouseServer else { return false }
        return feedHouseServer.supports("priority") && !feedHouseServer.supports("queue")
    }

    /// Posts Up Next's head when it differs from what the proxy was last told. Failures are silent: the next
    /// sync or Up Next change tries again.
    private func postPriority() async {
        guard let transport, let generation = accountGeneration,
              postsPriority, !isPostingPriority else { return }
        isPostingPriority = true
        defer { isPostingPriority = false }
        let rows = priorityRows()
        let digest = Data(rows.map { "\($0.feed)\n\($0.guid)\n\($0.enclosure)" }.joined(separator: "\n\n").utf8)
        let key = SHA256.hash(data: digest).map { String(format: "%02x", $0) }.joined()
        var state = await stateStore.proxyState(for: generation)
        guard state.postedDigest != key else { return }
        guard (try? await transport.feedhousePriority(rows)) != nil, accountGeneration == generation else { return }
        state = await stateStore.proxyState(for: generation)
        state.postedDigest = key
        await stateStore.saveProxyState(state)
    }

    /// Up Next changes are posted at most once per debounce window; no polling.
    private func observeUpNext(epoch: Int) {
        withObservationTracking {
            _ = libraryStore.session.queue
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.priorityObservation == epoch else { return }
                self.observeUpNext(epoch: epoch)
                self.schedulePriorityPost()
            }
        }
    }

    private func schedulePriorityPost() {
        guard priorityTask == nil else { return }
        let delay = priorityDebounce
        priorityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.priorityTask = nil
            await self.postPriority()
        }
    }

    private static func normalizedSecret(_ secret: String) -> String {
        secret.trimmingCharacters(in: .newlines)
    }

    private func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

private enum SyncFailure: LocalizedError {
    case timedOut
    case protocolRepairNeeded
    case fullRepairRequired

    var errorDescription: String? {
        switch self {
        case .timedOut: "Server didn’t respond in time"
        case .protocolRepairNeeded: "Run Full Repair to finish setup"
        case .fullRepairRequired: "Some changes need Full Repair to upload"
        }
    }
}
