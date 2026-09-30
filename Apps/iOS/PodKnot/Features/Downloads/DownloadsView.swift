import Foundation
import PodKnotCore
import SwiftUI

struct DownloadsView: View {

    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @State private var viewModel = DownloadsViewModel()

    var body: some View {
        let items = viewModel.items(in: downloads)
        let filteredItems = viewModel.filteredItems(items, libraryStore: libraryStore)
        Group {
            if items.isEmpty {
                ContentUnavailableView(
                    "No Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download episodes to listen without a connection.")
                )
                .accessibilityIdentifier("downloads.list")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        storageCard(items: items)

                        Picker("Downloads", selection: $viewModel.filter) {
                            ForEach(DownloadsViewModel.Filter.allCases) { filter in
                                Text(filter.rawValue).tag(filter)
                            }
                        }
                        .pickerStyle(.segmented)

                        if filteredItems.isEmpty {
                            ContentUnavailableView(
                                "No Unplayed Downloads",
                                systemImage: "checkmark.circle",
                                description: Text("All downloaded episodes have been played.")
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(
                                    Array(filteredItems.enumerated()),
                                    id: \.element.episodeID
                                ) { index, item in
                                    downloadRow(item)
                                    if index < filteredItems.count - 1 {
                                        Divider()
                                            .padding(.leading, 80)
                                    }
                                }
                            }
                            .background(
                                Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
                .background(Color(uiColor: .systemGroupedBackground))
                .accessibilityIdentifier("downloads.list")
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(DownloadsViewModel.Filter.allCases) { filter in
                        Button {
                            viewModel.filter = filter
                        } label: {
                            Label(
                                filter.rawValue,
                                systemImage: viewModel.filter == filter
                                    ? "checkmark"
                                    : "line.3.horizontal.decrease"
                            )
                        }
                    }
                } label: {
                    Label("Downloads options", systemImage: "ellipsis")
                }
            }
        }
    }

    private func storageCard(items: [DownloadSnapshot]) -> some View {
        let storageProgress = viewModel.storageProgress(for: downloads)
        return VStack(alignment: .leading, spacing: 8) {
            Text(
                "\(items.count) \(items.count == 1 ? "episode" : "episodes") · " +
                    viewModel.bytes(downloads.storageSummary.downloadedBytes)
            )
                .font(.headline)
            Text("\(viewModel.bytes(downloads.storageSummary.freeBytes)) available")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ProgressView(value: storageProgress)
                .accessibilityLabel("Downloaded storage")
                .accessibilityValue(
                    storageProgress.formatted(.percent.precision(.fractionLength(0)))
                )
        }
        .padding(16)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
    }

    private func downloadRow(_ item: DownloadSnapshot) -> some View {
        let episode = libraryStore.episode(id: item.episodeID)
        let podcast = libraryStore.podcast(feedID: item.episodeID.feedID)
        let title = episode?.title ?? "Unavailable Episode"

        return HStack(spacing: 0) {
            EpisodeRow(
                title: title,
                subtitle: viewModel.downloadSubtitle(for: item),
                artworkURL: episode?.artworkURL ?? podcast?.artworkURL,
                state: viewModel.episodeRowState(for: item),
                showsAction: false,
                layout: .compact
            )

            Menu {
                actionButtons(for: item, episode: episode)
            } label: {
                Label("Download options for \(title)", systemImage: "ellipsis")
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44)
            }
            .disabled(viewModel.pendingRemovals.contains(item.episodeID))
        }
        .accessibilityIdentifier(viewModel.rowIdentifier(for: item.episodeID))
    }


    @ViewBuilder
    private func actionButtons(for item: DownloadSnapshot, episode: StoredEpisode?) -> some View {
        let title = episode?.title ?? "Unavailable episode"

        switch item.state {
        case .queued, .downloading:
            Button("Cancel", role: .cancel) {
                downloads.cancel(item.episodeID)
            }
            .accessibilityLabel("Cancel download for \(title)")
        case .downloaded:
            if let episode, item.localURL == nil {
                Button("Download Again") {
                    downloads.start(episode)
                }
                .accessibilityLabel("Download \(title) again")
            }
            Button("Remove", role: .destructive) {
                viewModel.removeDownload(item.episodeID, downloads: downloads)
            }
            .accessibilityLabel("Remove download for \(title)")
        case .failed, .cancelled:
            if episode != nil {
                Button("Retry") {
                    downloads.retry(item.episodeID)
                }
                .accessibilityIdentifier("downloads.retry")
                .accessibilityLabel("Retry download for \(title)")
            }
            Button("Remove", role: .destructive) {
                viewModel.removeDownload(item.episodeID, downloads: downloads)
            }
            .accessibilityLabel("Remove download for \(title)")
        }
    }

}

#if DEBUG
#Preview("Downloads") {
    PreviewHost { _ in
        NavigationStack {
            DownloadsView()
        }
    }
}
#endif
