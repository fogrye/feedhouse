import Foundation
import FeedHouseCore
import SwiftUI

struct SyncExchangeRequest: Sendable {
    enum Kind: Sendable { case incremental, full }
    let generation: UUID?
    let kind: Kind
    let dueDomains: Set<GPodderSyncDomain>
    let deadline: Date
    let requestTimeout: TimeInterval
    var manual = false
    /// A pause or a return to the app: positions are exchanged without the proxy's extras (updates, Up Next).
    var listeningOnly = false
}

struct SyncExchangeOutcome: Sendable {
    let completedDomains: Set<GPodderSyncDomain>
    let didCompleteFullRepair: Bool
}

/// Owns scheduling opportunities. A BG launch is a finite execution grant, not a new worker.
@MainActor
final class AppMaintenanceCoordinator {
    /// `listening` exchanges positions alone: no feeds, no subscriptions.
    enum GrantWork { case short, repair, listening }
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
    /// Scheduling work started and not yet finished; `waitUntilIdle()` waits for it to drain.
    private var runningWork = 0
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var grants: [UUID: (work: GrantWork, deadline: Date)] = [:]
    /// Per domain: a pause hurries listening, not a subscription change waiting for its schedule.
    private var pendingUrgent: [GPodderSyncDomain: Date] = [:]
    private var nextRepairAttemptAt: Date?
    private var pendingDomains: Set<GPodderSyncDomain> = []
    /// Kept per domain: a pause exchanges listening alone, which must not put off the subscriptions.
    private var nextAutomaticExchange: [GPodderSyncDomain: Date] = [:]
    private var pausePush: Task<Void, Never>?
    /// The next exchange was asked for by a pause or a return to the app, and nothing since asked for more.
    private var wantsListeningOnly = false
    /// Asks the system for time in the background, calling the closure when it runs out; the result gives it back.
    var takeBackgroundTime: (@MainActor (_ expired: @escaping @MainActor () -> Void) -> @MainActor () -> Void)?
    /// The system's time held for pauses while the app isn't in front, by grant: at most one waits, and one before it
    /// may still be sending.
    private var backgroundPauses: [UUID: @MainActor () -> Void] = [:]
    private var waitingPause: UUID?
    private(set) var nextRefreshDate: Date?
    private(set) var nextRepairDate: Date?
    var onScheduleChanged: (@MainActor (Date?, Date?) -> Void)?
    /// Automatic downloads and cleanup share maintenance's power and network opportunities.
    var downloadAutomation: DownloadAutomation?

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
        library.onSyncNeeded = { [weak self] domain in self?.request(domain) }
    }

    func start() {
        started = true
        opportunity()
    }

    func stop() async {
        started = false
        scheduleRevision &+= 1
        timer?.cancel()
        timer = nil
        listeningResumed()
        let feedTask = self.feedTask
        let exchangeTask = self.exchangeTask
        self.feedTask = nil
        self.exchangeTask = nil
        feedTask?.cancel()
        exchangeTask?.cancel()
        grants.removeAll()
        environment.setBackgroundGrant(false)
        await sync.cancelSync()
        _ = await feedTask?.value
        _ = try? await exchangeTask?.value
        await library.flushPersistence()
    }

    /// Only `.background` leaves the foreground. `.inactive` (Control Center, app switcher, system
    /// alerts) must not cancel in-flight work: a cancelled push is marked uncertain and can block uploads.
    func scenePhaseChanged(_ phase: ScenePhase) {
        Diagnostics.log(.lifecycle, "scene \(phase)")
        sceneChanged(active: phase != .background)
        if phase == .active { foregroundEntered() }
    }

    /// Opening the app pulls remote changes unless both domains exchanged recently.
    func foregroundEntered() {
        spawn { [weak self] in
            guard let self, started, (try? await library.syncAccount()) != nil,
                  let statuses = try? await library.syncDomainStatuses() else { return }
            let date = now()
            let stale = statuses.filter { status in
                let age = status.domain == .playback ? Self.foregroundListeningAge : Self.foregroundSyncAge
                return status.errorCode != "authentication"
                    && (status.lastSuccessfulAt.map { date.timeIntervalSince($0) >= age } ?? true)
            }.map(\.domain)
            guard !stale.isEmpty else { return }
            Diagnostics.log(.schedule, "foreground sync requested: \(stale.map(\.rawValue).sorted().joined(separator: ", "))")
            if pendingUrgent.isEmpty { wantsListeningOnly = stale == [.playback] }
            pendingDomains.formUnion(stale)
            for domain in stale { pendingUrgent[domain] = min(pendingUrgent[domain] ?? date, date) }
            opportunity()
        }
    }

    static let foregroundSyncAge: TimeInterval = 120
    /// Listening goes stale sooner: the player carries over what was just heard on another one.
    static let foregroundListeningAge: TimeInterval = 30

    /// A pause that lasts sends its position, so another player can carry on from it. Nothing is sent when playback
    /// goes on within the delay.
    func listeningPaused() {
        listeningResumed()
        // Behind the lock screen nothing runs once audio stops, so the wait itself needs a grant. A navigation
        // prompt or a quick tap on the headphones ends it before anything is sent.
        var held: (id: UUID, deadline: Date)?
        if environment.snapshot.execution != .foreground, let takeBackgroundTime {
            let id = UUID()
            let deadline = now().addingTimeInterval(20)
            backgroundPauses[id] = takeBackgroundTime { [weak self] in self?.endBackgroundPause(id) }
            waitingPause = id
            beginBackgroundGrant(id, deadline: deadline)
            held = (id, deadline)
        }
        pausePush = Task { @MainActor [weak self, sleep] in
            try? await sleep(.seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.pausePush = nil
            self.waitingPause = nil
            self.requestListeningUrgently(listeningOnly: true)
            guard let held else { return }
            _ = await self.runBackground(.listening, deadline: held.deadline, id: held.id)
            self.endBackgroundPause(held.id)
        }
    }

    /// Playback goes on, or the app sends everything: a pause still waiting sends nothing. One already sending
    /// finishes.
    func listeningResumed() {
        guard let pausePush else { return }
        pausePush.cancel()
        self.pausePush = nil
        if let waitingPause { endBackgroundPause(waitingPause) }
    }

    private func endBackgroundPause(_ id: UUID) {
        guard let release = backgroundPauses.removeValue(forKey: id) else { return }
        if waitingPause == id {
            waitingPause = nil
            pausePush?.cancel()
            pausePush = nil
        }
        spawn { [weak self] in
            await self?.revokeBackgroundGrant(id)
            release()
        }
    }

    /// Everything else waiting goes along unless this is `listeningOnly`.
    private func requestListeningUrgently(listeningOnly: Bool) {
        // Never narrows an urgent exchange already asked for.
        wantsListeningOnly = listeningOnly && (pendingUrgent.isEmpty || wantsListeningOnly)
        pendingDomains.insert(.playback)
        for domain in listeningOnly ? [.playback] : pendingDomains { pendingUrgent[domain] = now() }
        opportunity()
    }

    func sceneChanged(active: Bool) {
        environment.setSceneActive(active)
        sync.queueSync.setActive(active)
        if !environment.snapshot.mayExecute {
            spawn { await self.cancelUnownedWork() }
        }
    }

    func accountChanged() {
        pendingDomains.formUnion([.subscriptions, .playback])
        opportunity()
    }

    func audioChanged(active: Bool) {
        environment.setAudioActive(active)
        if !environment.snapshot.mayExecute {
            spawn { await self.cancelUnownedWork() }
        }
    }

    /// Local changes wait in the outbox for the next scheduled exchange; nothing syncs immediately.
    func request(_ domain: GPodderSyncDomain) {
        pendingDomains.insert(domain)
        opportunity()
    }

    /// Leaving the app sends the position now, and everything else waiting with it.
    func flushBackgroundBoundary() {
        listeningResumed()
        requestListeningUrgently(listeningOnly: false)
    }

    /// Whether the exchange about to start for `domains` is listening alone; asked once per exchange.
    private func takesListeningOnly(_ domains: Set<GPodderSyncDomain>) -> Bool {
        defer { wantsListeningOnly = false }
        return wantsListeningOnly && domains == [.playback]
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

    /// Registers a grant synchronously; `runBackground` with the same id takes it over.
    func beginBackgroundGrant(_ id: UUID, deadline: Date) {
        grants[id] = (.short, deadline)
        environment.setBackgroundGrant(true)
    }

    func revokeBackgroundGrant(_ id: UUID) async {
        grants.removeValue(forKey: id)
        environment.setBackgroundGrant(!grants.isEmpty)
        await cancelUnownedWork()
        // In the foreground the grant does not change execution, so the environment will not wake the
        // scheduler that the grant was holding back.
        opportunity()
    }

    /// Recomputes due dates inline, so a BG launch can publish its successor before completing
    /// instead of racing suspension with the fire-and-forget `opportunity()`.
    func settleSchedule() async {
        guard started else { return }
        scheduleRevision &+= 1
        timer?.cancel()
        timer = nil
        await reschedule(revision: scheduleRevision)
    }

    /// Returns once nothing the coordinator started is still running: no pending reschedule, feed refresh or
    /// exchange. Timers waiting for a later due date don't count, so a test can check that an opportunity did nothing.
    func waitUntilIdle() async {
        while runningWork > 0 {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    private func spawn(_ work: @escaping @MainActor () async -> Void) {
        runningWork += 1
        Task { @MainActor [weak self] in
            await work()
            self?.finishWork()
        }
    }

    /// Builds the request when the task starts, so a deadline read there reflects grants at that moment.
    private func startExchange(_ request: @escaping @MainActor (AppMaintenanceCoordinator) -> SyncExchangeRequest) {
        exchangeTask = Task { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            return await self.sync.exchange(request: request(self))
        }
        spawn { [weak self] in
            guard let self else { return }
            _ = try? await self.exchangeTask?.value
            self.exchangeTask = nil
            self.opportunity()
        }
    }

    private func finishWork() {
        runningWork -= 1
        guard runningWork == 0 else { return }
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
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
        downloadAutomation?.environmentChanged(environment.snapshot)
        scheduleRevision &+= 1
        let revision = scheduleRevision
        timer?.cancel()
        timer = nil
        spawn { [weak self] in await self?.reschedule(revision: revision) }
    }

    private func reschedule(revision: Int) async {
        guard started, revision == scheduleRevision else { return }
        let date = now()
        let feedDue = await feeds.nextEligibleDate()
        guard started, revision == scheduleRevision else { return }
        let account = try? await library.syncAccount()
        guard started, revision == scheduleRevision else { return }
        let statuses = (try? await library.syncDomainStatuses()) ?? []
        guard started, revision == scheduleRevision else { return }
        let dates = automaticDomainDates(statuses: statuses, at: date)
        let eligible = Set(dates.keys)
        if account != nil {
            // A domain excluded from automatic exchange (authentication) must not stay urgent.
            pendingDomains.formIntersection(eligible)
            pendingUrgent = pendingUrgent.filter { eligible.contains($0.key) }
        }
        let incremental = account == nil ? nil : eligible.compactMap { dates[$0] }.min()
        let retry = statuses.compactMap(\.retryAt).max()
        let repair = account == nil || eligible.count != 2 ? nil : account.map { account in
            max(
                account.needsFullRepair ? date : (account.lastFullActionPull ?? .distantPast).addingTimeInterval(24 * 3600),
                retry ?? .distantPast,
                nextRepairAttemptAt ?? .distantPast
            )
        }
        nextRepairDate = repair
        nextRefreshDate = minDate(feedDue, incremental, nil)
        onScheduleChanged?(nextRefreshDate, nextRepairDate)
        DiagnosticsLog.shared.recordSchedule(refresh: nextRefreshDate, repair: nextRepairDate)
        // A grant past its deadline is abandoned; it must not hold foreground work back indefinitely.
        let expired = grants.filter { $0.value.deadline <= date }.map(\.key)
        if !expired.isEmpty {
            Diagnostics.log(.schedule, "dropped \(expired.count) expired background grant(s)")
            for id in expired { grants.removeValue(forKey: id) }
            environment.setBackgroundGrant(!grants.isEmpty)
        }
        guard environment.snapshot.mayExecute else { return }
        // A live grant owns the work; look again once it runs out in case nobody revokes it.
        if let grantDeadline = grants.values.map(\.deadline).min() {
            timer = Task { [sleep, now] in
                try? await sleep(.seconds(max(0, grantDeadline.timeIntervalSince(now()))))
                guard !Task.isCancelled else { return }
                await self.reschedule(revision: revision)
            }
            return
        }
        if feedDue.map({ $0 <= date }) == true && environment.snapshot.networkSatisfied && feedTask == nil {
            Diagnostics.log(.schedule, "feed refresh started")
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.feeds.refreshDueFeeds(reason: .scheduled, deadline: self.activeDeadline())
                self.feedTask = nil
                self.opportunity()
            }
            feedTask = task
            spawn { await task.value }
        }
        if incremental.map({ $0 <= date }) == true && environment.snapshot.mayExchange && exchangeTask == nil {
            // Foreground and audio execution have no OS budget; a tight deadline aborts pushes mid-flight.
            let deadline = activeDeadline() ?? date.addingTimeInterval(90)
            let requestTimeout: TimeInterval = activeDeadline() == nil ? 30 : 10
            let domains = Set(eligible.filter { dates[$0].map { $0 <= date } ?? false })
            guard !domains.isEmpty else { return }
            Diagnostics.log(.schedule, "incremental exchange started: \(domains.map(\.rawValue).sorted().joined(separator: ", "))")
            pendingDomains.subtract(domains)
            for domain in domains {
                pendingUrgent[domain] = nil
                nextAutomaticExchange[domain] = date.addingTimeInterval(environment.snapshot.exchangeInterval)
            }
            let listeningOnly = takesListeningOnly(domains)
            startExchange { _ in
                SyncExchangeRequest(
                    generation: account?.generation, kind: .incremental,
                    dueDomains: domains, deadline: deadline, requestTimeout: requestTimeout,
                    listeningOnly: listeningOnly
                )
            }
        }
        if repair.map({ $0 <= date }) == true && environment.snapshot.mayRepairAutomatically && exchangeTask == nil {
            nextRepairAttemptAt = date.addingTimeInterval(60)
            Diagnostics.log(.schedule, "full repair started")
            startExchange { coordinator in
                SyncExchangeRequest(
                    generation: account?.generation, kind: .full,
                    dueDomains: Set([.subscriptions, .playback]),
                    deadline: coordinator.activeDeadline() ?? date.addingTimeInterval(60), requestTimeout: 60
                )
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

    private func automaticDomainDates(statuses: [SyncDomainStatus], at date: Date) -> [GPodderSyncDomain: Date] {
        Dictionary(uniqueKeysWithValues: statuses.compactMap { status -> (GPodderSyncDomain, Date)? in
            guard status.errorCode != "authentication" else { return nil }
            let cadence = status.lastSuccessfulAt?.addingTimeInterval(environment.snapshot.exchangeInterval) ?? date
            let desired = pendingUrgent[status.domain]
                ?? max(cadence, nextAutomaticExchange[status.domain] ?? .distantPast)
            return (status.domain, max(desired, status.retryAt ?? .distantPast))
        })
    }

    private func perform(work: GrantWork, deadline: Date) async -> Bool {
        if let exchangeTask { _ = try? await exchangeTask.value }
        let account = try? await library.syncAccount()
        let feedDue = await feeds.nextEligibleDate().map { $0 <= now() } ?? false
        guard environment.snapshot.networkSatisfied else { return account == nil && !feedDue }
        // RSS is not dependent on account authentication or remote exchange health.
        async let feedResult = work == .listening
            ? nil : feeds.refreshDueFeeds(reason: .scheduled, deadline: deadline)
        var remoteSucceeded = true
        if let account {
            let statuses = (try? await library.syncDomainStatuses()) ?? []
            let date = now()
            let dates = automaticDomainDates(statuses: statuses, at: date)
            let due = Set(dates.keys.filter { dates[$0]! <= date })
            let repairDue = (account.needsFullRepair ||
                (account.lastFullActionPull ?? .distantPast).addingTimeInterval(24 * 3600) <= date)
                && statuses.allSatisfy { ($0.retryAt ?? .distantPast) <= date }
                && (nextRepairAttemptAt ?? .distantPast) <= date
            let domains: Set<GPodderSyncDomain> = work == .repair
                ? (repairDue && dates.count == 2 ? [.subscriptions, .playback] : [])
                : work == .listening ? due.intersection([.playback]) : due
            if !domains.isEmpty {
                pendingDomains.subtract(domains)
                for domain in domains {
                    pendingUrgent[domain] = nil
                    nextAutomaticExchange[domain] = date.addingTimeInterval(environment.snapshot.exchangeInterval)
                }
                if work == .repair { nextRepairAttemptAt = date.addingTimeInterval(60) }
                let request = SyncExchangeRequest(
                    generation: account.generation, kind: work == .repair ? .full : .incremental,
                    dueDomains: domains, deadline: deadline,
                    requestTimeout: work == .repair ? 60 : 10,
                    listeningOnly: work != .repair && takesListeningOnly(domains)
                )
                let outcome = await sync.exchange(request: request)
                remoteSucceeded = work == .repair ? outcome.didCompleteFullRepair :
                    outcome.completedDomains.isSuperset(of: domains)
            }
        }
        let feedsOutcome = await feedResult
        opportunity()
        return remoteSucceeded && feedsOutcome.map { $0.failed == 0 && !$0.cancelled } ?? true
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
