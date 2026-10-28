import Foundation
import FeedHouseCore
import SwiftUI

struct DownloadsView: View {

    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.playbackDockHeight) private var dockHeight
    @Environment(\.setPlaybackDockHidden) private var setDockHidden
    @Environment(\.selectPlaybackDockTab) private var selectDockTab
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @State private var viewModel = DownloadsViewModel()
    @State private var showsSettings = false

    var body: some View {
        let items = viewModel.items(in: downloads, libraryStore: libraryStore)
        let filteredItems = viewModel.filteredItems(items, libraryStore: libraryStore)
        List {
            Section {
                storageCard(items: items)
            }

            if items.isEmpty {
                emptyState
                    .plainListRow()
            } else {
                Section {
                    if filteredItems.isEmpty {
                        ContentUnavailableView(
                            "No Unplayed Downloads",
                            systemImage: "checkmark.circle",
                            description: Text("All downloaded episodes have been played.")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else {
                        ForEach(filteredItems, id: \.episodeID) { item in
                            downloadRow(item)
                        }
                    }
                } header: {
                    if !viewModel.isSelecting {
                        Text("All Downloads")
                    }
                } footer: {
                    if viewModel.isStorageFull(items) {
                        Text("Downloads resume when there’s space. Remove finished episodes to make room.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(20)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("downloads.list")
        .navigationTitle(viewModel.isSelecting ? viewModel.selectionTitle : "Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(viewModel.isSelecting)
        .toolbar { toolbarContent(items: items) }
        .safeAreaInset(edge: .bottom) {
            if viewModel.isSelecting {
                removeSelectionBar
            }
        }
        .overlay(alignment: .bottom) {
            if let message = viewModel.removalMessage {
                undoToast(message)
                    .padding(.bottom, dockHeight + 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.removalMessage)
        .animation(.easeInOut(duration: 0.25), value: viewModel.isSelecting)
        .confirmationDialog(
            "\(viewModel.removeSelectionTitle)?",
            isPresented: $viewModel.confirmingRemoval,
            titleVisibility: .visible
        ) {
            Button(viewModel.removeSelectionTitle, role: .destructive) {
                viewModel.removeSelection(downloads: downloads)
            }
            .accessibilityIdentifier("downloads.confirmRemove")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The episodes stay in your library. You can download them again anytime.")
        }
        .onChange(of: viewModel.isSelecting) { _, selecting in
            setDockHidden(selecting)
        }
        .onDisappear {
            setDockHidden(false)
            viewModel.commitPendingRemoval(downloads: downloads)
        }
        .navigationDestination(item: $viewModel.episodeInfo) { episodeID in
            EpisodeDetailView(episodeID: episodeID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(isPresented: $showsSettings) {
            DownloadSettingsView(onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbarContent(items: [DownloadSnapshot]) -> some ToolbarContent {
        if viewModel.isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Cancel") {
                    viewModel.endSelecting()
                }
                .accessibilityIdentifier("downloads.select.cancel")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Remove", role: .destructive) {
                    viewModel.confirmingRemoval = true
                }
                .tint(.red)
                .disabled(viewModel.selection.isEmpty)
                .accessibilityIdentifier("downloads.select.remove")
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        viewModel.beginSelecting()
                    } label: {
                        Label("Select", systemImage: "checkmark.circle")
                    }
                    .disabled(items.isEmpty)
                    .accessibilityIdentifier("downloads.select")

                    Picker(selection: $viewModel.filter) {
                        ForEach(DownloadsViewModel.Filter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    } label: {
                        Label("Show", systemImage: "line.3.horizontal.decrease")
                    }
                    .pickerStyle(.menu)

                    Divider()

                    Button {
                        showsSettings = true
                    } label: {
                        Label("Download Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("downloads.settings")
                } label: {
                    Label("Downloads options", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("downloads.options")
            }
        }
    }

    // MARK: Storage

    private func storageCard(items: [DownloadSnapshot]) -> some View {
        let storageFull = viewModel.isStorageFull(items)
        let storageProgress = storageFull ? 1 : viewModel.storageProgress(for: downloads)
        return VStack(alignment: .leading, spacing: 8) {
            Text(viewModel.summaryTitle(for: items, downloads: downloads))
                .font(.headline)
            Text(viewModel.availabilityText(for: items, downloads: downloads))
                .font(.subheadline)
                .foregroundStyle(storageFull ? AnyShapeStyle(.brown) : AnyShapeStyle(.secondary))
            ProgressView(value: storageProgress)
                .accessibilityLabel("Downloaded storage")
                .accessibilityValue(
                    storageProgress.formatted(.percent.precision(.fractionLength(0)))
                )
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("downloads.storage")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Downloads", systemImage: "arrow.down.circle")
        } description: {
            Text("Download episodes to listen without a connection.")
        } actions: {
            Button("Browse Library") {
                selectDockTab(.library)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("downloads.browseLibrary")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    // MARK: Rows

    private func downloadRow(_ item: DownloadSnapshot) -> some View {
        let episode = libraryStore.episode(id: item.episodeID)
        let podcast = libraryStore.podcast(feedID: item.episodeID.feedID)
        let title = episode?.title ?? "Unavailable Episode"
        let isSelected = viewModel.selection.contains(item.episodeID)

        return HStack(spacing: 0) {
            EpisodeRow(
                title: title,
                subtitle: viewModel.downloadSubtitle(for: item, podcastTitle: podcast?.title),
                artworkURL: episode?.artworkURL ?? podcast?.artworkURL,
                state: viewModel.episodeRowState(for: item),
                showsAction: false,
                layout: .compact
            )
            .contextMenu {
                if !viewModel.isSelecting {
                    rowActions(for: item, episode: episode)
                }
            }

            if viewModel.isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .frame(width: 44, height: 44)
                    .padding(.trailing, 4)
                    .accessibilityHidden(true)
            } else if let progress = viewModel.transferProgress(item) {
                Button {
                    downloads.cancel(item.episodeID)
                } label: {
                    DownloadProgressRing(progress: progress)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 4)
                .accessibilityLabel("Stop download of \(title)")
                .accessibilityIdentifier("downloads.stop")
            } else if viewModel.showsRetryButton(item), episode != nil {
                Button {
                    downloads.retry(item.episodeID)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 4)
                .accessibilityLabel("Retry download of \(title)")
                .accessibilityIdentifier("downloads.retry")
            } else {
                Menu {
                    rowActions(for: item, episode: episode)
                } label: {
                    Label("Download options for \(title)", systemImage: "ellipsis")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .tint(.secondary)
                .padding(.trailing, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if viewModel.isSelecting { viewModel.toggleSelection(item.episodeID) }
        }
        .accessibilityAddTraits(viewModel.isSelecting ? .isButton : [])
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(viewModel.failureDetail(for: item) ?? "")
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !viewModel.isSelecting {
                Button(role: .destructive) {
                    viewModel.remove([item.episodeID], downloads: downloads)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                // The app's accent tint would otherwise override the destructive red.
                .tint(.red)
                .accessibilityLabel("Remove Download")
            }
        }
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier(viewModel.rowIdentifier(for: item.episodeID))
    }

    @ViewBuilder
    private func rowActions(for item: DownloadSnapshot, episode: StoredEpisode?) -> some View {
        let title = episode?.title ?? "Unavailable episode"

        if episode != nil {
            Button {
                viewModel.episodeInfo = item.episodeID
            } label: {
                Label("Episode Info", systemImage: "info.circle")
            }
        }

        if viewModel.isActive(item) {
            Button {
                downloads.cancel(item.episodeID)
            } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
            .accessibilityLabel("Cancel download for \(title)")
        } else if viewModel.canRetry(item), episode != nil {
            Button {
                downloads.retry(item.episodeID)
            } label: {
                Label("Retry Download", systemImage: "arrow.clockwise")
            }
            .accessibilityIdentifier("downloads.retry")
            .accessibilityLabel("Retry download for \(title)")
        } else if let episode, item.localURL == nil {
            Button {
                downloads.start(episode)
            } label: {
                Label("Download Again", systemImage: "arrow.down.circle")
            }
            .accessibilityIdentifier("downloads.downloadAgain")
            .accessibilityLabel("Download \(title) again")
        }

        Divider()

        Button(role: .destructive) {
            viewModel.remove([item.episodeID], downloads: downloads)
        } label: {
            Label("Remove Download", systemImage: "trash")
        }
        .accessibilityIdentifier("downloads.remove")
        .accessibilityLabel("Remove download for \(title)")
    }

    // MARK: Selection and undo

    private var removeSelectionBar: some View {
        Button(role: .destructive) {
            viewModel.confirmingRemoval = true
        } label: {
            Text(viewModel.selection.isEmpty ? "Remove Downloads" : viewModel.removeSelectionTitle)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(.red)
        .disabled(viewModel.selection.isEmpty)
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .accessibilityIdentifier("downloads.select.removeBar")
    }

    private func undoToast(_ message: String) -> some View {
        HStack(spacing: 16) {
            Text(message)
                .font(.subheadline.weight(.medium))
            Button("Undo") {
                viewModel.undoRemoval()
            }
            .font(.subheadline.weight(.semibold))
            .accessibilityIdentifier("downloads.undo")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads.removedToast")
    }
}

/// A moving transfer's trailing control: progress around the ring, Stop in the middle.
private struct DownloadProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 3)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.accentColor)
                .frame(width: 10, height: 10)
        }
        .frame(width: 30, height: 30)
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

#Preview("Downloads - Empty") {
    PreviewHost(.empty) { _ in
        NavigationStack {
            DownloadsView()
        }
    }
}
#endif
