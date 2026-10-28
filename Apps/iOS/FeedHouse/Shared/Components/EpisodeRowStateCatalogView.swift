#if DEBUG
import SwiftUI

struct EpisodeRowStateCatalogView: View {
    private let artworkURL = URL(fileURLWithPath: "/tmp/catalog-artwork")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EpisodeRow(
                    title: "What the climate data tells us about our changing cities and the " +
                        "temperature record",
                    subtitle: "Today · 42 min",
                    artworkURL: artworkURL
                )
                .accessibilityIdentifier("episode.row.catalog.available.long-title")
                EpisodeRow(
                    title: "Available",
                    subtitle: "Yesterday · 42 min",
                    artworkURL: artworkURL,
                    state: .available
                )
                .accessibilityIdentifier("episode.row.catalog.available")
                EpisodeRow(
                    title: "In Progress",
                    subtitle: "Today · 30 min left",
                    artworkURL: artworkURL,
                    state: .inProgress(progress: 0.4)
                )
                .accessibilityIdentifier("episode.row.catalog.inProgress")
                EpisodeRow(
                    title: "In Progress + Downloaded",
                    subtitle: "Today · 30 min left",
                    artworkURL: artworkURL,
                    state: .inProgress(progress: 0.4, isDownloaded: true)
                )
                .accessibilityIdentifier("episode.row.catalog.inProgress.downloaded")
                EpisodeRow(
                    title: "Playing",
                    subtitle: "Today · 19 min left",
                    artworkURL: artworkURL,
                    state: .playing(progress: 0.55)
                )
                .accessibilityIdentifier("episode.row.catalog.playing")
                EpisodeRow(
                    title: "Downloading",
                    subtitle: "Downloading 46% · 42 min",
                    artworkURL: artworkURL,
                    state: .downloading(progress: 0.46)
                )
                .accessibilityIdentifier("episode.row.catalog.downloading")
                EpisodeRow(
                    title: "Downloaded",
                    subtitle: "Today · 42 min",
                    artworkURL: artworkURL,
                    state: .downloaded
                )
                .accessibilityIdentifier("episode.row.catalog.downloaded")
                EpisodeRow(
                    title: "Played",
                    subtitle: "Played · Today · 42 min",
                    artworkURL: artworkURL,
                    state: .played
                )
                .accessibilityIdentifier("episode.row.catalog.played")
                EpisodeRow(
                    title: "Failed",
                    subtitle: "Download failed · Today · 42 min",
                    artworkURL: artworkURL,
                    state: .failed
                )
                .accessibilityIdentifier("episode.row.catalog.failed")
                EpisodeRow(
                    title: "Storage Blocked",
                    subtitle: "Waiting for space · 42 min",
                    artworkURL: artworkURL,
                    state: .storageBlocked
                )
                .accessibilityIdentifier("episode.row.catalog.storageBlocked")
                EpisodeRow(
                    title: "Queued",
                    subtitle: "Up Next · Today · 42 min",
                    artworkURL: artworkURL,
                    state: .queued
                )
                .accessibilityIdentifier("episode.row.catalog.queued")
                EpisodeRow(
                    title: "No artwork",
                    subtitle: "Today · 42 min"
                )
                .accessibilityIdentifier("episode.row.catalog.available.no-artwork")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Episode Rows")
        .tint(AppTheme.primary)
    }
}

#Preview("Episode rows · all states") {
    PreviewHost { _ in
        NavigationStack {
            EpisodeRowStateCatalogView()
        }
    }
}

#Preview("Episode rows · dark") {
    PreviewHost { _ in
        EpisodeRowStateCatalogView()
            .preferredColorScheme(.dark)
    }
}
#endif
