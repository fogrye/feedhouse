import BackgroundTasks
import Foundation

@MainActor
final class BackgroundRequestScheduler {
    static let syncTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync"
    static let repairTaskIdentifier = "xyz.kuvshynov.PodKnot.next.sync-repair"
    private var scheduledRefresh: Date?
    private var scheduledRepair: Date?
    private var backgroundScheduleGeneration = 0

    func scheduleBackgroundRequests(refresh: Date?, repair: Date?) {
        let current = Date()
        let refresh = stableDueDate(refresh, existing: scheduledRefresh, now: current)
        let repair = stableDueDate(repair, existing: scheduledRepair, now: current)
        guard refresh != scheduledRefresh || repair != scheduledRepair else { return }
        backgroundScheduleGeneration &+= 1
        let generation = backgroundScheduleGeneration
        BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
            let pendingDates = requests.map { ($0.identifier, $0.earliestBeginDate) }
            Task { @MainActor [weak self] in
                guard let self, self.backgroundScheduleGeneration == generation else { return }
                if self.submitIfChanged(Self.syncTaskIdentifier, date: refresh, pendingDates: pendingDates) {
                    self.scheduledRefresh = refresh
                }
                if self.submitIfChanged(Self.repairTaskIdentifier, date: repair, pendingDates: pendingDates) {
                    self.scheduledRepair = repair
                }
            }
        }
    }

    private func stableDueDate(_ candidate: Date?, existing: Date?, now: Date) -> Date? {
        guard let candidate, candidate <= now, let existing, existing <= now else { return candidate }
        return existing
    }

    private func submitIfChanged(_ identifier: String, date: Date?, pendingDates: [(String, Date?)]) -> Bool {
        let existing = pendingDates.first { $0.0 == identifier }
        if existing?.1 == date { return true }
        if let date, let pendingDate = existing?.1,
           date <= Date(), pendingDate <= Date() {
            return true
        }
        if existing != nil { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        guard let date else { return true }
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
            return true
        } catch {
            return false
        }
    }
}
