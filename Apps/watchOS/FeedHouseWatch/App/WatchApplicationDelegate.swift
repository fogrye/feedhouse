import Foundation
import WatchKit

@MainActor
final class WatchApplicationDelegate: NSObject, WKApplicationDelegate {
    private weak var runtime: WatchRuntime?
    private var pendingTasks: [WKRefreshBackgroundTask] = []

    func connect(_ runtime: WatchRuntime) {
        self.runtime = runtime
        let tasks = pendingTasks
        pendingTasks.removeAll()
        handleTasks(tasks, with: runtime)
        scheduleRefresh()
    }

    /// Every six hours at most; the refresh itself does nothing while the iPhone's catalog is recent.
    private func scheduleRefresh() {
        // `@Sendable`: WatchKit may call this off the main actor, and an inherited isolation would trap.
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: Date().addingTimeInterval(6 * 3600), userInfo: nil
        ) { @Sendable _ in }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        guard let runtime else {
            pendingTasks.append(contentsOf: backgroundTasks)
            return
        }
        handleTasks(Array(backgroundTasks), with: runtime)
    }

    private func handleTasks(_ tasks: [WKRefreshBackgroundTask], with runtime: WatchRuntime) {
        var urlTasks: [WKURLSessionRefreshBackgroundTask] = []
        for task in tasks {
            if let task = task as? WKURLSessionRefreshBackgroundTask {
                guard task.sessionIdentifier == "xyz.kuvshynov.FeedHouse.watch.downloads" else {
                    task.setTaskCompletedWithSnapshot(false)
                    continue
                }
                urlTasks.append(task)
            } else if let task = task as? WKSnapshotRefreshBackgroundTask {
                task.setTaskCompleted(restoredDefaultState: true,
                                      estimatedSnapshotExpiration: .distantFuture, userInfo: nil)
            } else if task is WKApplicationRefreshBackgroundTask {
                Task {
                    try? await runtime.refresh()
                    await runtime.background()
                    scheduleRefresh()
                    task.setTaskCompletedWithSnapshot(false)
                }
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
        if !urlTasks.isEmpty {
            runtime.downloads.completeBackgroundEvents {
                for task in urlTasks { task.setTaskCompletedWithSnapshot(false) }
            }
        }
    }
}
