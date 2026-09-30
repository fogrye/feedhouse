import PodKnotCore
import SwiftUI

/// The download entry for an episode's menus, matching its current download state: Download, Cancel Download,
/// Retry Download or Remove Download.
struct EpisodeDownloadMenuItem: View {
    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    let episodeID: EpisodeID

    var body: some View {
        if let episode = libraryStore.episode(id: episodeID) {
            switch downloads.items[episodeID]?.state {
            case .queued, .downloading:
                Button("Cancel Download", systemImage: "xmark.circle") {
                    downloads.cancel(episodeID)
                }
                .accessibilityIdentifier("episode.download.cancel")
            case .failed:
                Button("Retry Download", systemImage: "arrow.clockwise") {
                    downloads.retry(episodeID)
                }
                .accessibilityIdentifier("episode.download.retry")
            case .downloaded where downloads.localURL(for: episodeID) != nil:
                Button("Remove Download", systemImage: "trash", role: .destructive) {
                    Task { await downloads.remove(episodeID) }
                }
                .accessibilityIdentifier("episode.download.remove")
            default:
                Button("Download", systemImage: "arrow.down.circle") {
                    downloads.start(episode)
                }
                .accessibilityIdentifier("episode.download")
            }
        }
    }
}

/// The Following menu's switch for leaving one podcast out of automatic downloads.
struct PodcastAutoDownloadToggle: View {
    let podcastGUID: String
    let onToggle: () -> Void
    @AppStorage(DownloadPreferences.excludedPodcastsKey) private var excludedData = Data()

    var body: some View {
        let included = !DownloadPreferences.decodeExcludedPodcasts(excludedData).contains(podcastGUID)
        Button {
            onToggle()
            DownloadPreferences.setAutoDownload(!included, podcastGUID: podcastGUID)
        } label: {
            FollowingMenuRow(title: "Auto-Download", systemImage: included ? "checkmark" : nil)
        }
        .accessibilityValue(included ? "On" : "Off")
        .accessibilityIdentifier("podcast.autoDownload.toggle")
    }
}
