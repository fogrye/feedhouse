import Foundation
import PodKnotCore

struct SyncExchangeRequest: Sendable {
    enum Kind: Sendable { case incremental, full }
    let generation: UUID?
    let kind: Kind
    let dueDomains: Set<GPodderSyncDomain>
    let deadline: Date
    let requestTimeout: TimeInterval
}

struct SyncExchangeOutcome: Sendable {
    let completedDomains: Set<GPodderSyncDomain>
    let didCompleteFullRepair: Bool
}

/// Owns scheduling opportunities. A BG launch is a finite execution grant, not a new worker.
@MainActor
final class AppMaintenanceCoordinator {
    enum GrantWork { case short, repair }
    private let library: LibraryStore
    private let sync: GPodderSyncService
    private let feeds: FeedRefreshService
    let environment: MaintenanceEnvironment
    private var started = false
    private let now: () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private var timer: Task<Void, Never>?
    private var scheduleRevision = 0
    private var feedTask: Task<Void, Never>?
    private var exchangeTask: Task<SyncExchangeOutcome, Error>?
    private var grants: [UUID: (work: GrantWork, deadline: Date)] = [:]
    private var pendingUrgent: Date?
    private var nextRepairAttemptAt: Date?
    private var pendingDomains: Set<GPodderSyncDomain> = []
    private var nextForegroundExchange: Date?
    private(set) var nextRefreshDate: Date?
    private(set) var nextRepairDate: Date?
    var onScheduleChanged: (@MainActor (Date?, Date?) -> Void)?

    init(library: LibraryStore, sync: GPodderSyncService, feeds: FeedRefreshService,
         environment: MaintenanceEnvironment = MaintenanceEnvironment(),
         now: @escaping () -> Date = Date.init,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.library = library
        self.sync = sync
        self.feeds = feeds
        self.environment = environment
        self.now = now
        self.sleep = sleep
        environment.onChange = { [weak self] in self?.opportunity() }
        library.onSyncNeeded = { [weak self] domain, urgency in self?.request(domain, urgency: urgency) }
    }

    func start() {
        started = true
        opportunity()
    }

    func sceneChanged(active: Bool) {
        environment.setSceneActive(active)
        if !environment.snapshot.mayExecute {
            Task { await cancelUnownedWork() }
        }
    }

    func accountChanged() {
        pendingDomains.formUnion([.subscriptions, .playback])
        opportunity()
    }

    func audioChanged(active: Bool) {
        environment.setAudioActive(active)
        if !environment.snapshot.mayExecute {
            Task { await cancelUnownedWork() }
        }
    }

    func playbackBoundary() {
        request(.playback, urgency: .immediate)
    }

    func request(_ domain: GPodderSyncDomain, urgency: GPodderSyncUrgency) {
        pendingDomains.insert(domain)
        if urgency == .immediate && pendingUrgent == nil {
            pendingUrgent = now().addingTimeInterval(10)
        }
        opportunity()
    }

    func flushBackgroundBoundary() {
        pendingDomains.insert(.playback)
        pendingUrgent = now()
        opportunity()
    }

    /// Used by BG refresh/processing; returns false on expiry or unfinished requested work.
    func runBackground(_ work: GrantWork, deadline: Date, id: UUID = UUID()) async -> Bool {
        started = true
        grants[id] = (work, deadline)
        environment.setBackgroundGrant(true)
        defer {
            grants.removeValue(forKey: id)
            environment.setBackgroundGrant(!grants.isEmpty)
            opportunity()
        }
        guard deadline > now() else { return false }
        if work == .repair && !environment.snapshot.mayRepairAutomatically { return true }
        let result = await perform(work: work, deadline: deadline)
        return result && !Task.isCancelled && now() < deadline
    }

    func revokeBackgroundGrant(_ id: UUID) async {
        grants.removeValue(forKey: id)
        environment.setBackgroundGrant(!grants.isEmpty)
        await cancelUnownedWork()
    }

    private func cancelUnownedWork() async {
        guard environment.snapshot.execution == .suspended else { return }
        timer?.cancel()
        feedTask?.cancel()
        exchangeTask?.cancel()
        await sync.cancelSync()
        _ = await feedTask?.value
        _ = try? await exchangeTask?.value
    }

    private func opportunity() {
        guard started else { return }
        scheduleRevision &+= 1
        let revision = scheduleRevision
        timer?.cancel()
        timer = nil
        Task { @MainActor [weak self] in await self?.reschedule(revision: revision) }
    }

    private func reschedule(revision: Int) async {
        let date = now()
        let feedDue = await feeds.nextEligibleDate()
        let account = try? await library.syncAccount()
        let statuses = (try? await library.syncDomainStatuses()) ?? []
        guard revision == scheduleRevision else { return }
        let allDomains: Set<GPodderSyncDomain> = [.subscriptions, .playback]
        let blocked = Set(statuses.filter { $0.errorCode == "authentication" }.map(\.domain))
        let eligible = allDomains.subtracting(blocked)
        let dates = Dictionary(uniqueKeysWithValues: statuses.map { status in
            let cadence = status.lastSuccessfulAt?.addingTimeInterval(environment.snapshot.exchangeInterval)
                ?? nextForegroundExchange ?? date
            let desired = pendingDomains.contains(status.domain) && pendingUrgent != nil
                ? pendingUrgent! : cadence
            return (status.domain, max(desired, status.retryAt ?? .distantPast))
        })
        let incremental = account == nil ? nil :
            eligible.map { dates[$0] ?? max(pendingUrgent ?? nextForegroundExchange ?? date, date) }.min()
        let retry = statuses.compactMap(\.retryAt).max()
        let repair = account == nil || !blocked.isEmpty ? nil : account.map { account in
            max(
                account.needsFullRepair ? date : (account.lastFullActionPull ?? .distantPast).addingTimeInterval(24 * 3600),
                retry ?? .distantPast,
                nextRepairAttemptAt ?? .distantPast
            )
        }
        nextRepairDate = repair
        nextRefreshDate = minDate(feedDue, incremental, nil)
        onScheduleChanged?(nextRefreshDate, nextRepairDate)
        guard environment.snapshot.mayExecute else { return }
        if feedDue.map({ $0 <= date }) == true && environment.snapshot.networkSatisfied && feedTask == nil {
            feedTask = Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.feeds.refreshDueFeeds(reason: .scheduled, deadline: self.activeDeadline())
                self.feedTask = nil
                self.opportunity()
            }
        }
        if incremental.map({ $0 <= date }) == true && environment.snapshot.mayExchange && exchangeTask == nil {
            let deadline = activeDeadline() ?? date.addingTimeInterval(20)
            let domains = Set(eligible.filter {
                (dates[$0] ?? max(pendingUrgent ?? nextForegroundExchange ?? date, date)) <= date
            })
            guard !domains.isEmpty else { return }
            pendingDomains.subtract(domains)
            if pendingDomains.isEmpty { pendingUrgent = nil }
            nextForegroundExchange = date.addingTimeInterval(environment.snapshot.exchangeInterval)
            exchangeTask = Task { @MainActor [weak self] in
                guard let self else { throw CancellationError() }
                return await self.sync.exchange(request: SyncExchangeRequest(
                    generation: account?.generation, kind: .incremental,
                    dueDomains: domains, deadline: deadline, requestTimeout: 10
                ))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.exchangeTask?.value
                self.exchangeTask = nil
                self.opportunity()
            }
        }
        if repair.map({ $0 <= date }) == true && environment.snapshot.mayRepairAutomatically && exchangeTask == nil {
            nextRepairAttemptAt = date.addingTimeInterval(60)
            exchangeTask = Task { @MainActor [weak self] in
                guard let self else { throw CancellationError() }
                return await self.sync.exchange(request: SyncExchangeRequest(
                    generation: account?.generation, kind: .full,
                    dueDomains: Set([.subscriptions, .playback]),
                    deadline: self.activeDeadline() ?? date.addingTimeInterval(60), requestTimeout: 60
                ))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.exchangeTask?.value
                self.exchangeTask = nil
                self.opportunity()
            }
        }
        let next = minDate(
            environment.snapshot.networkSatisfied ? feedDue : nil,
            environment.snapshot.networkSatisfied ? incremental : nil,
            environment.snapshot.mayRepairAutomatically ? repair : nil
        )
        guard let next, next > date else { return }
        timer = Task { [sleep, now] in
            try? await sleep(.seconds(max(0, next.timeIntervalSince(now()))))
            guard !Task.isCancelled else { return }
            await self.reschedule(revision: revision)
        }
    }

    private func perform(work: GrantWork, deadline: Date) async -> Bool {
        let account = try? await library.syncAccount()
        let feedDue = await feeds.nextEligibleDate().map { $0 <= now() } ?? false
        guard environment.snapshot.networkSatisfied else { return account == nil && !feedDue }
        // RSS is not dependent on account authentication or remote exchange health.
        async let feedResult = feeds.refreshDueFeeds(reason: .scheduled, deadline: deadline)
        var remoteSucceeded = true
        if let account {
            let request = SyncExchangeRequest(
                generation: account.generation, kind: work == .repair ? .full : .incremental,
                dueDomains: Set([.subscriptions, .playback]), deadline: deadline,
                requestTimeout: work == .repair ? 60 : 10
            )
            let outcome = await sync.exchange(request: request)
            remoteSucceeded = work == .repair ? outcome.didCompleteFullRepair :
                outcome.completedDomains.count == 2
        }
        let feedsOutcome = await feedResult
        opportunity()
        return remoteSucceeded && feedsOutcome.failed == 0 && !feedsOutcome.cancelled
    }

    private func activeDeadline() -> Date? {
        if environment.snapshot.execution == .foreground || environment.snapshot.execution == .audio {
            return nil
        }
        return grants.values.map(\.deadline).max()
    }

    private func minDate(_ a: Date?, _ b: Date?, _ c: Date?) -> Date? {
        [a, b, c].compactMap { $0 }.min()
    }
}
