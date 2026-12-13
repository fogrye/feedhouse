import FeedHouseCore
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

/// The Following menu's switch for one podcast's automatic downloads. It shows what will happen, whatever the
/// Settings switch and the podcast's groups say, and turning it on or off holds for this podcast.
struct PodcastAutoDownloadToggle: View {
    let podcastGUID: String
    let feedID: FeedID
    @Environment(GroupLibrary.self) private var groups
    @Environment(LibraryStore.self) private var libraryStore
    // Read so the row redraws when any of the settings it depends on changes.
    @AppStorage(DownloadPreferences.autoDownloadKey) private var autoDownloadSwitch = false
    @AppStorage(DownloadPreferences.excludedPodcastsKey) private var excludedData = Data()
    @AppStorage(DownloadPreferences.includedPodcastsKey) private var includedData = Data()

    var body: some View {
        let preferences = DownloadPreferences(defaults: .standard)
        let overrides = GroupDownloadOverrides(
            groups: groups.groups, podcasts: libraryStore.podcast(feedID: feedID).map { [$0] } ?? []
        )
        let isOn = DownloadAutomationPolicy.autoDownload(
            podcastGUID: podcastGUID, feedID: feedID, preferences: preferences, overrides: overrides
        ) != .off
        Button {
            DownloadPreferences.setAutoDownload(
                !isOn, podcastGUID: podcastGUID,
                onWithoutChoice: DownloadAutomationPolicy.autoDownloadsWithoutChoice(
                    feedID: feedID, preferences: preferences, overrides: overrides
                )
            )
        } label: {
            FollowingMenuLabel(title: "Auto-Download", isOn: isOn)
        }
        .tint(.primary)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityIdentifier("podcast.autoDownload.toggle")
    }
}
