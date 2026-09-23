import Foundation
import PodKnotCore
import SwiftUI

// swiftlint:disable:next type_body_length
struct DownloadsView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case unplayed = "Unplayed"

        var id: Self { self }
    }

    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @State private var filter: Filter = .all
    @State private var pendingRemovals: Set<EpisodeID> = []

    private var items: [DownloadSnapshot] {
        downloads.items.values.sorted {
            if $0.episodeID.feedID.rawValue == $1.episodeID.feedID.rawValue {
                return $0.episodeID.guid < $1.episodeID.guid
            }
            return $0.episodeID.feedID.rawValue < $1.episodeID.feedID.rawValue
        }
    }

    private var filteredItems: [DownloadSnapshot] {
        guard filter == .unplayed else {
            return items
        }
        return items.filter { item in
            guard let episode = libraryStore.episode(id: item.episodeID),
                  let duration = episode.duration,
                  duration > 0
            else {
                return true
            }
            return episode.progress < duration
        }
    }

    private var storageProgress: Double {
        let downloaded = downloads.storageSummary.downloadedBytes
        let total = downloaded + downloads.storageSummary.freeBytes
        guard total > 0 else {
            return 0
        }
        return Double(downloaded) / Double(total)
    }

    var body: some View {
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
                        storageCard

                        Picker("Downloads", selection: $filter) {
                            ForEach(Filter.allCases) { filter in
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
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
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
                    ForEach(Filter.allCases) { filter in
                        Button {
                            self.filter = filter
                        } label: {
                            Label(
                                filter.rawValue,
                                systemImage: self.filter == filter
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

    private var storageCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "\(items.count) \(items.count == 1 ? "episode" : "episodes") · " +
                    bytes(downloads.storageSummary.downloadedBytes)
            )
                .font(.headline)
            Text("\(bytes(downloads.storageSummary.freeBytes)) available")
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
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func downloadRow(_ item: DownloadSnapshot) -> some View {
        let episode = libraryStore.episode(id: item.episodeID)
        let podcast = libraryStore.podcast(feedID: item.episodeID.feedID)
        let title = episode?.title ?? "Unavailable Episode"

        return HStack(spacing: 0) {
            EpisodeRow(
                title: title,
                subtitle: downloadSubtitle(for: item),
                artworkURL: episode?.artworkURL ?? podcast?.artworkURL,
                state: episodeRowState(for: item),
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
            .disabled(pendingRemovals.contains(item.episodeID))
        }
        .accessibilityIdentifier(rowIdentifier(for: item.episodeID))
    }

    private func episodeRowState(for item: DownloadSnapshot) -> EpisodeRowState {
        switch item.state {
        case .queued:
            .downloading(progress: 0)
        case let .downloading(progress):
            .downloading(progress: normalized(progress))
        case .downloaded:
            item.localURL == nil ? .failed : .downloaded
        case .failed(.storageFull):
            .storageBlocked
        case .failed, .cancelled:
            .failed
        }
    }

    private func downloadSubtitle(for item: DownloadSnapshot) -> String {
        switch item.state {
        case .queued:
            return "Waiting to download"
        case let .downloading(progress):
            let percentage = normalized(progress)
                .formatted(.percent.precision(.fractionLength(0)))
            let expected = item.bytesExpected > 0 ? bytes(item.bytesExpected) : "unknown size"
            return "Downloading \(percentage) · \(bytes(item.bytesWritten)) of \(expected)"
        case .downloaded:
            return item.localURL == nil ? "Offline" : "Available offline"
        case let .failed(failure):
            return failureMessage(failure)
        case .cancelled:
            return "Download cancelled"
        }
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
                removeDownload(item.episodeID)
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
                removeDownload(item.episodeID)
            }
            .accessibilityLabel("Remove download for \(title)")
        }
    }

    private func removeDownload(_ episodeID: EpisodeID) {
        guard pendingRemovals.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingRemovals.remove(episodeID) }
            await downloads.remove(episodeID)
        }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }

    private func normalized(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    private func failureMessage(_ failure: DownloadFailure) -> String {
        switch failure {
        case let .transport(message: message):
            message.isEmpty ? "Download failed" : message
        case .storageFull:
            "Storage full"
        case .missingFile:
            "Saved audio unavailable"
        case .invalidTaskIdentity:
            "Download needs to restart"
        case .persistence:
            "Couldn’t save download"
        }
    }

    private func rowIdentifier(for episodeID: EpisodeID) -> String {
        "download.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
