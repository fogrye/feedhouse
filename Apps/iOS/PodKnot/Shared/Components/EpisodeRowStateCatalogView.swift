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
                    subtitle: "Sep 20, 2026 · 42:00",
                    artworkURL: artworkURL
                )
                .accessibilityIdentifier("episode.row.catalog.available.long-title")
                EpisodeRow(
                    title: "Available",
                    subtitle: "Sep 20, 2026 · 42:00",
                    artworkURL: artworkURL,
                    state: .available
                )
                .accessibilityIdentifier("episode.row.catalog.available")
                EpisodeRow(
                    title: "In Progress",
                    subtitle: "12:00 played · 30:00",
                    artworkURL: artworkURL,
                    state: .inProgress(progress: 0.4)
                )
                .accessibilityIdentifier("episode.row.catalog.inProgress")
                EpisodeRow(
                    title: "Playing",
                    subtitle: "Playing · 18:54",
                    artworkURL: artworkURL,
                    state: .playing(progress: 0.55)
                )
                .accessibilityIdentifier("episode.row.catalog.playing")
                EpisodeRow(
                    title: "Downloading",
                    subtitle: "Downloading 70%",
                    artworkURL: artworkURL,
                    state: .downloading(progress: 0.7)
                )
                .accessibilityIdentifier("episode.row.catalog.downloading")
                EpisodeRow(
                    title: "Downloaded",
                    subtitle: "Downloaded · 42 MB",
                    artworkURL: artworkURL,
                    state: .downloaded
                )
                .accessibilityIdentifier("episode.row.catalog.downloaded")
                EpisodeRow(
                    title: "Played",
                    subtitle: "Played",
                    artworkURL: artworkURL,
                    state: .played
                )
                .accessibilityIdentifier("episode.row.catalog.played")
                EpisodeRow(
                    title: "Failed",
                    subtitle: "Download failed",
                    artworkURL: artworkURL,
                    state: .failed
                )
                .accessibilityIdentifier("episode.row.catalog.failed")
                EpisodeRow(
                    title: "Storage Blocked",
                    subtitle: "Storage full",
                    artworkURL: artworkURL,
                    state: .storageBlocked
                )
                .accessibilityIdentifier("episode.row.catalog.storageBlocked")
                EpisodeRow(
                    title: "Queued",
                    subtitle: "Queued · 42:00",
                    artworkURL: artworkURL,
                    state: .queued
                )
                .accessibilityIdentifier("episode.row.catalog.queued")
                EpisodeRow(
                    title: "No artwork",
                    subtitle: "Sep 20, 2026 · 42:00"
                )
                .accessibilityIdentifier("episode.row.catalog.available.no-artwork")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Episode Rows")
        .tint(AppTheme.petrol.primary)
    }
}
#endif
