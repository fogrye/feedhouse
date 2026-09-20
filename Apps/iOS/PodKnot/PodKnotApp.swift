import SwiftUI
import UIKit

@MainActor
private final class DownloadSessionDelegateBridge: NSObject, UIApplicationDelegate {
    private var downloads: DownloadService?
    private var backgroundEventsCompletion: (() -> Void)?

    func connect(_ downloads: DownloadService) {
        self.downloads = downloads
        forwardBackgroundEventsCompletion()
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
        forwardBackgroundEventsCompletion()
    }

    private func forwardBackgroundEventsCompletion() {
        guard let downloads, let completion = backgroundEventsCompletion else {
            return
        }
        backgroundEventsCompletion = nil
        downloads.completeBackgroundEvents(completion)
    }
}
@main
struct PodKnotApp: App {
    @UIApplicationDelegateAdaptor(DownloadSessionDelegateBridge.self) private var appDelegate
    private let downloadService: DownloadService
    private let artworkStore: ArtworkStore
    private let libraryStore: LibraryStore
    private let playbackController: PlaybackController
    private let playerProxy: PlayerProxy
    private let systemAudioBridge: SystemAudioBridge
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    // swiftlint:disable:next function_body_length
    init() {
        artworkStore = ArtworkStore()

        do {
#if DEBUG
            let scenario = UITestFixtureCatalog.currentScenario
            let libraryStore: LibraryStore
            if let scenario {
                libraryStore = try UITestFixtureCatalog.makeLibraryStore(for: scenario)
                if UITestFixtureCatalog.resetsState {
                    try UITestFixtureCatalog.seed(scenario, into: libraryStore)
                }
            } else {
                libraryStore = try LibraryStore()
            }

            let fixtureEngine: ManualPlaybackEngine?
            if let scenario {
                fixtureEngine = UITestFixtureCatalog.playbackEngine(for: scenario)
            } else {
                fixtureEngine = nil
            }
            let engine: any PlaybackEngine
            if let fixtureEngine {
                engine = fixtureEngine
            } else {
                engine = AVPlayerPlaybackEngine()
            }
#else
            let libraryStore = try LibraryStore()
            let engine: any PlaybackEngine = AVPlayerPlaybackEngine()
#endif
#if DEBUG
            let downloadDirectory: URL?
            let downloadSessionConfiguration: URLSessionConfiguration?
            if let scenario {
                downloadDirectory = try UITestFixtureCatalog.downloadsDirectory(for: scenario)
                downloadSessionConfiguration = UITestFixtureCatalog.downloadSessionConfiguration(for: scenario)
            } else {
                downloadDirectory = nil
                downloadSessionConfiguration = nil
            }
#else
            let downloadDirectory: URL? = nil
            let downloadSessionConfiguration: URLSessionConfiguration? = nil
#endif
            let downloadService = try DownloadService(
                library: libraryStore,
                directory: downloadDirectory,
                sessionConfiguration: downloadSessionConfiguration
            )
#if DEBUG
            if let scenario, UITestFixtureCatalog.resetsState {
                try UITestFixtureCatalog.configure(downloadService, for: scenario, store: libraryStore)
            } else {
                downloadService.restore()
            }
#else
            downloadService.restore()
#endif
            self.downloadService = downloadService

            self.libraryStore = libraryStore
            let controller = PlaybackController(library: libraryStore, downloads: downloadService, engine: engine)
            playbackController = controller
            playerProxy = PlayerProxy(controller: controller, artworkStore: artworkStore)
            systemAudioBridge = SystemAudioBridge(controller: controller)
            appDelegate.connect(downloadService)
#if DEBUG
            if let scenario, let fixtureEngine {
                UITestFixtureCatalog.configure(fixtureEngine, for: scenario)
            }
#endif
        } catch {
            fatalError("Unable to open the local library: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--podknot-episode-row-catalog") {
                    EpisodeRowStateCatalogView()
                } else {
                    AppShell()
                }
#else
                AppShell()
#endif
            }
                .environment(libraryStore)
                .environment(artworkStore)
                .environment(playerProxy)
                .environment(downloadService)
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .inactive || phase == .background else { return }
                    playbackController.saveForBackground()
                }
        }
    }
}
