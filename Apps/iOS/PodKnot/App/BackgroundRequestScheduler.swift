import BackgroundTasks
import Foundation

/// Mirrors the coordinator's due dates into BGTaskScheduler requests.
///
/// The OS pending set is the only source of truth: launching a task consumes its request, so a
/// locally cached "already scheduled" date would suppress the resubmit and strand the schedule.
@MainActor
final class BackgroundRequestScheduler {
    static let syncTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync"
    static let repairTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync-repair"
    private var desired: (refresh: Date?, repair: Date?)?
    private var worker: Task<Void, Never>?

    func scheduleBackgroundRequests(refresh: Date?, repair: Date?) {
        desired = (refresh, repair)
        guard worker == nil else { return }
        worker = Task { @MainActor [weak self] in await self?.drain() }
    }

    /// Awaited by a BG launch before completing, so the next request exists before suspension.
    func flush() async {
        await worker?.value
    }

    private func drain() async {
        while let target = desired {
            desired = nil
            let pending = await BGTaskScheduler.shared.pendingTaskRequests()
            let pendingDates = pending.map { ($0.identifier, $0.earliestBeginDate) }
            submitIfChanged(Self.syncTaskIdentifier, date: target.refresh, pendingDates: pendingDates)
            submitIfChanged(Self.repairTaskIdentifier, date: target.repair, pendingDates: pendingDates)
        }
        worker = nil
    }

    private func submitIfChanged(_ identifier: String, date: Date?, pendingDates: [(String, Date?)]) {
        let existing = pendingDates.first { $0.0 == identifier }
        if let existing, existing.1 == date { return }
        // Both overdue: the pending request already asks for "as soon as possible".
        if let date, let pendingDate = existing?.1, date <= Date(), pendingDate <= Date() { return }
        let name = identifier == Self.repairTaskIdentifier ? "repair" : "sync"
        if existing != nil {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            if date == nil { Diagnostics.log(.background, "\(name) request cancelled") }
        }
        guard let date else { return }
        do {
            if identifier == Self.repairTaskIdentifier {
                let request = BGProcessingTaskRequest(identifier: identifier)
                request.requiresExternalPower = true
                request.requiresNetworkConnectivity = true
                request.earliestBeginDate = date
                try BGTaskScheduler.shared.submit(request)
            } else {
                let request = BGAppRefreshTaskRequest(identifier: identifier)
                request.earliestBeginDate = date
                try BGTaskScheduler.shared.submit(request)
            }
            Diagnostics.log(.background, "\(name) request submitted for \(date.formatted(date: .omitted, time: .standard))")
        } catch {
            Diagnostics.log(.background, "\(name) request failed: \(error.localizedDescription)")
        }
    }
}
