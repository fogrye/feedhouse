import BackgroundTasks
import UIKit
import UserNotifications

/// Time the system lets the app run in the background, given back once.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String, expired: @escaping @MainActor () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                expired()
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    typealias RuntimeLoader = @MainActor () -> Task<AppRuntime, Error>

    private var runtimeLoader: RuntimeLoader?
    private var downloads: DownloadService?
    private weak var playbackController: PlaybackController?
    private weak var maintenance: AppMaintenanceCoordinator?
    private weak var notifications: EpisodeNotificationService?
    private weak var backup: ICloudBackupService?
    private var earlyResponses: [UNNotificationResponse] = []
    private var backgroundEventsCompletion: (() -> Void)?
    private var playbackTaskID = UIBackgroundTaskIdentifier.invalid
    private var playbackTaskGeneration = 0
    private var backgroundWork: [UUID: Task<Void, Never>] = [:]
    private let backgroundScheduler = BackgroundRequestScheduler()
    private let crashReporter = CrashReporter()
    func setRuntimeLoader(_ loader: @escaping RuntimeLoader) {
        runtimeLoader = loader
    }

    func connect(_ runtime: AppRuntime) {
        downloads = runtime.downloadService
        playbackController = runtime.playbackController
        maintenance = runtime.maintenance
        notifications = runtime.notificationService
        backup = runtime.backupService
        DiagnosticsLog.shared.environment = runtime.maintenance.environment
        for response in earlyResponses { runtime.notificationService.receive(response: response) }
        earlyResponses.removeAll()
        runtime.maintenance.onScheduleChanged = { [weak self] refresh, repair in
            self?.backgroundScheduler.scheduleBackgroundRequests(refresh: refresh, repair: repair)
        }
        runtime.maintenance.takeBackgroundTime = { expired in
            let time = BackgroundTime(name: "FeedHouse pause", expired: expired)
            return { time.end() }
        }
        forwardBackgroundEventsCompletion()
    }

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        crashReporter.start()
#if DEBUG
        UITestAnimationSpeed.applyIfRequested()
#endif
        UNUserNotificationCenter.current().delegate = self
        // Launch handlers written here inherit @MainActor isolation, which Swift 6 checks at entry:
        // they must be delivered on the main queue, or the isolation assertion traps.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: BackgroundRequestScheduler.syncTaskIdentifier, using: .main) { [weak self] task in
            guard let self, let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundTask(refresh, work: .short, budget: 25)
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: BackgroundRequestScheduler.repairTaskIdentifier, using: .main) { [weak self] task in
            guard let self, let processing = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleBackgroundTask(processing, work: .repair, budget: 60)
        }
        // WatchConnectivity launches the app in the background to deliver a Watch command; no scene connects
        // then, so the UI never starts the runtime. The companion starts with the runtime here instead, or
        // that command and every later one go unanswered until the app is opened.
        if let runtimeTask = runtimeLoader?() {
            Task { @MainActor [weak self] in
                guard let runtime = try? await runtimeTask.value else { return }
                self?.connect(runtime)
                runtime.companion.start()
            }
        }
        return true
    }


    func application(
        _: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadService.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundEventsCompletion = completionHandler
        guard let runtimeTask = runtimeLoader?() else { return }
        Task { @MainActor [weak self] in
            guard let self, let runtime = try? await runtimeTask.value else { return }
            self.connect(runtime)
        }
    }
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        guard let runtimeTask = runtimeLoader?() else { return }
        Task { @MainActor in
            guard let runtime = try? await runtimeTask.value else { return }
            await runtime.gPodderSyncService.restore()
            await runtime.notificationService.deliverPending()
            runtime.maintenance.sceneChanged(active: application.applicationState == .active)
        }
    }

    private func forwardBackgroundEventsCompletion() {
        guard let downloads, let completion = backgroundEventsCompletion else { return }
        backgroundEventsCompletion = nil
        downloads.completeBackgroundEvents(completion)
    }

    private func handleBackgroundTask(_ task: BGTask, work: AppMaintenanceCoordinator.GrantWork,
                                      budget: TimeInterval) {
        let id = UUID()
        let deadline = Date().addingTimeInterval(budget)
        // Called on an arbitrary queue: @Sendable keeps it from inheriting (and asserting) @MainActor.
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                Diagnostics.log(.background, "\(work) task expiring")
                self.backgroundWork[id]?.cancel()
                await self.maintenance?.revokeBackgroundGrant(id)
            }
        }
        backgroundWork[id] = Task { @MainActor [weak self] in
            guard let self, let loader = self.runtimeLoader else {
                task.setTaskCompleted(success: false)
                return
            }
            Diagnostics.log(.background, "\(work) task launched")
            let success: Bool
            if let runtime = try? await loader().value, !Task.isCancelled {
                self.connect(runtime)
                await runtime.gPodderSyncService.restore()
                success = await runtime.maintenance.runBackground(work, deadline: deadline, id: id)
            } else {
                success = false
            }
            // This launch consumed its request; submit the successor before the app may be suspended.
            // Detached from this task's cancellation so an expired run still reads the store.
            let maintenance = self.maintenance
            await Task { @MainActor in await maintenance?.settleSchedule() }.value
            await self.backgroundScheduler.flush()
            Diagnostics.log(.background, "\(work) task finished: \(Task.isCancelled ? "expired" : success ? "ok" : "incomplete")")
            task.setTaskCompleted(success: success && !Task.isCancelled)
            self.backgroundWork.removeValue(forKey: id)
        }
    }

    func saveAndSyncPlaybackForBackground(_ application: UIApplication) {
        playbackTaskGeneration &+= 1
        let generation = playbackTaskGeneration
        let grantID = UUID()
        endPlaybackTask(application)
        playbackTaskID = application.beginBackgroundTask(withName: "FeedHouse playback checkpoint") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playbackTaskGeneration == generation else { return }
                self.endPlaybackTask(application)
                self.playbackTaskGeneration &+= 1
                await self.maintenance?.revokeBackgroundGrant(grantID)
            }
        }
        let deadline = Date().addingTimeInterval(20)
        // Claim the grant before the scene suspends execution, so an in-flight exchange survives
        // the checkpoint save instead of being cancelled (and its upload marked uncertain).
        maintenance?.beginBackgroundGrant(grantID, deadline: deadline)
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Cancellation of optional network work never cancels the local checkpoint.
            do {
                try await self.playbackController?.saveAndFlushForBackground()
            } catch {
                // A newer save may hold the task by now.
                if self.playbackTaskGeneration == generation { self.endPlaybackTask(application) }
                await self.maintenance?.revokeBackgroundGrant(grantID)
                return
            }
            guard self.playbackTaskGeneration == generation else {
                await self.maintenance?.revokeBackgroundGrant(grantID)
                return
            }
            self.maintenance?.flushBackgroundBoundary()
            if let maintenance = self.maintenance, deadline > Date() {
                _ = await maintenance.runBackground(.short, deadline: deadline, id: grantID)
            } else {
                // Suspended past the deadline before syncing: an unrevoked grant would stall foreground work.
                await self.maintenance?.revokeBackgroundGrant(grantID)
            }
            // After sync, so a backup never spends the grant the exchange needs.
            if self.playbackTaskGeneration == generation, deadline.timeIntervalSinceNow > 5 {
                await self.backup?.backUpIfDue()
            }
            guard self.playbackTaskGeneration == generation else { return }
            self.endPlaybackTask(application)
        }
    }

    private func endPlaybackTask(_ application: UIApplication) {
        guard playbackTaskID != .invalid else { return }
        application.endBackgroundTask(playbackTaskID)
        playbackTaskID = .invalid
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        if let notifications { notifications.receive(response: response) }
        else { earlyResponses.append(response) }
    }
}
