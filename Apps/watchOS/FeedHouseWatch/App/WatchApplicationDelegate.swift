import Foundation
import Observation
import WatchKit

@MainActor
final class WatchApplicationDelegate: NSObject, WKApplicationDelegate {
    /// Owned here, not by the scene, so background launches can load the library without a UI.
    let model: WatchAppModel
    /// Created at launch and activated before the library opens, so WatchConnectivity content that woke the app
    /// is buffered from the start. Nil in UI-test fixture runs, which never touch WatchConnectivity.
    private let session: CompanionSession?
    /// Receives the iPhone's complication pushes from launch, which can happen before the library opens.
    private let widgetBridge: WatchWidgetBridge?

    override init() {
        #if DEBUG
        if WatchFixtures.scenario != nil {
            session = nil
            widgetBridge = nil
            model = WatchAppModel {
                WatchCompanion(uiTestingLibrary: $0.library, player: $0.player, artwork: $0.artwork)
            }
            super.init()
            return
        }
        #endif
        let session = CompanionSession()
        let widgetBridge = WatchWidgetBridge(session: session)
        self.session = session
        self.widgetBridge = widgetBridge
        model = WatchAppModel {
            widgetBridge.attach(library: $0.library, player: $0.player)
            return WatchCompanion(library: $0.library, player: $0.player, downloads: $0.downloads,
                                  artwork: $0.artwork, session: session)
        }
        super.init()
    }

    func applicationDidFinishLaunching() {
        session?.start()
        widgetBridge?.start()
        scheduleRefresh()
    }

    /// UIKit's lifecycle, not the scene phase, because it runs before WatchConnectivity reports the change in
    /// reachability that deactivation causes.
    func applicationWillResignActive() { model.companion?.playback.applicationWillResignActive() }
    func applicationDidBecomeActive() { model.companion?.playback.applicationDidBecomeActive() }

    /// Every six hours at most; the refresh itself does nothing while the iPhone's catalog is recent.
    private func scheduleRefresh() {
        // `@Sendable`: WatchKit may call this off the main actor, and an inherited isolation would trap.
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: Date().addingTimeInterval(6 * 3600), userInfo: nil
        ) { @Sendable _ in }
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        var urlTasks: [WKURLSessionRefreshBackgroundTask] = []
        for task in backgroundTasks {
            if let task = task as? WKURLSessionRefreshBackgroundTask {
                guard task.sessionIdentifier == "xyz.kuvshynov.FeedHouse.watch.downloads" else {
                    task.setTaskCompletedWithSnapshot(false)
                    continue
                }
                urlTasks.append(task)
            } else if let task = task as? WKSnapshotRefreshBackgroundTask {
                task.setTaskCompleted(restoredDefaultState: true,
                                      estimatedSnapshotExpiration: .distantFuture, userInfo: nil)
            } else if task is WKWatchConnectivityRefreshBackgroundTask {
                complete([task]) { [model] in
                    await model.load()
                    await model.companion?.finishBackgroundDelivery()
                }
            } else if task is WKApplicationRefreshBackgroundTask {
                complete([task]) { [model] in
                    await model.load()
                    if let runtime = model.runtime {
                        try? await runtime.refresh()
                        await runtime.background()
                    }
                }
                scheduleRefresh()
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
        if !urlTasks.isEmpty {
            complete(urlTasks) { [model] in
                await model.load()
                guard let runtime = model.runtime else { return }
                await withCheckedContinuation { continuation in
                    runtime.downloads.completeBackgroundEvents { continuation.resume() }
                }
            }
        }
    }

    /// watchOS kills a background launch that holds its task past 15 s (crash reports from build 1:
    /// "CSLHandleBackgroundWCSessionAction watchdog transgression … 15.00 seconds"). The tasks complete when the
    /// work finishes or after 10 s, whichever is first; unfinished work carries on while the app still runs.
    private func complete(_ tasks: [WKRefreshBackgroundTask], work: @escaping @MainActor () async -> Void) {
        let once = BackgroundTaskCompletion(tasks)
        Task {
            try? await Task.sleep(for: .seconds(10))
            once.complete()
        }
        Task {
            await work()
            once.complete()
        }
    }
}

@MainActor
private final class BackgroundTaskCompletion {
    private var tasks: [WKRefreshBackgroundTask]?

    init(_ tasks: [WKRefreshBackgroundTask]) { self.tasks = tasks }

    func complete() {
        guard let tasks else { return }
        self.tasks = nil
        for task in tasks { task.setTaskCompletedWithSnapshot(false) }
    }
}

@MainActor
@Observable
final class WatchAppModel {
    private(set) var runtime: WatchRuntime?
    private(set) var companion: WatchCompanion?
    private(set) var error: String?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private let makeCompanion: @MainActor (WatchRuntime) -> WatchCompanion

    init(makeCompanion: @escaping @MainActor (WatchRuntime) -> WatchCompanion) {
        self.makeCompanion = makeCompanion
    }

    /// Single flight: concurrent callers wait for the load in progress, and a loaded model returns at once.
    func load() async {
        guard runtime == nil else { return }
        if let loading {
            await loading.value
            return
        }
        let task = Task { await self.performLoad() }
        loading = task
        await task.value
        loading = nil
    }

    private func performLoad() async {
        error = nil
        do {
            let runtime = try await WatchRuntime.load()
            let companion = makeCompanion(runtime)
            self.runtime = runtime
            self.companion = companion
            companion.start()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
