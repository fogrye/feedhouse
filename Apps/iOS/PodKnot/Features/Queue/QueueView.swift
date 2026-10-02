import PodKnotCore
import SwiftUI
import UIKit

struct QueueView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(\.pushNavigationRoute) private var push

    @State private var viewModel = QueueViewModel()
    var body: some View {
        Group {
            if player.queue.isEmpty {
                ContentUnavailableView(
                    "Up Next Is Empty",
                    systemImage: "text.line.first.and.arrowtriangle.forward",
                    description: Text("Episodes you add to Up Next will appear here.")
                )
                .accessibilityIdentifier("queue.empty")
            } else {
                List {
                    Text(
                        viewModel.editMode.isEditing
                            ? "Drag items to reorder" : viewModel.queueCount(for: player)
                    )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(
                        Array(player.queue.enumerated()),
                        id: \.element.episodeID
                    ) { index, row in
                        let isPlayed = viewModel.isPlayed(row.episodeID, libraryStore: libraryStore)

                        HStack(spacing: 0) {
                            EpisodeRow(
                                title: row.title,
                                subtitle: viewModel.queueSubtitle(
                                    for: row.episodeID, libraryStore: libraryStore
                                ),
                                artworkURL: row.artworkURL,
                                state: .queued,
                                showsAction: false
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // A hidden link makes the row open the episode without List adding a disclosure chevron.
                            .background {
                                if !viewModel.editMode.isEditing {
                                    NavigationLink(value: AppShellViewModel.EpisodeRoute(episodeID: row.episodeID)) {
                                        EmptyView()
                                    }
                                    .opacity(0)
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityIdentifier(viewModel.queueIdentifier(for: row.episodeID))
                            .accessibilityLabel("\(row.title), \(row.podcastTitle)")
                            .accessibilityValue("Position \(index + 1) of \(player.queue.count)")
                            .accessibilityHint("Opens episode details.")
                            if !viewModel.editMode.isEditing {
                                Button {
                                    player.playQueued(row.episodeID)
                                } label: {
                                    VStack(spacing: 3) {
                                        Image(systemName: "forward.frame.fill")
                                            .font(.system(size: 21, weight: .medium))
                                        Text("Next").font(.system(size: 10))
                                    }
                                    .frame(width: 52, height: 52)
                                }
                                .buttonStyle(.borderless)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityLabel("Play \(row.title) now")
                                .accessibilityIdentifier("queue.playQueued")
                            }
                        }
                        // The card color goes on the content, not `listRowBackground`: any row background, even
                        // nil, draws over List's reorder control in edit mode. Editing drops it, or the handle
                        // column would show the default row color beside the card in dark mode.
                        .background(
                            viewModel.editMode.isEditing ? Color.clear : Color(uiColor: .secondarySystemGroupedBackground)
                        )
                        .accessibilityActions {
                            Button("Play Now") {
                                player.playQueued(row.episodeID)
                            }
                            if index > 0 {
                                Button("Move to Top") {
                                    player.moveQueue(from: index, to: 0)
                                }
                                .accessibilityIdentifier("queue.moveToTop")
                                Button("Move Up") {
                                    player.moveQueue(from: index, to: index - 1)
                                }
                            }
                            if index < player.queue.count - 1 {
                                Button("Move Down") {
                                    player.moveQueue(from: index, to: index + 1)
                                }
                            }
                            Button(isPlayed ? "Mark as Unplayed" : "Mark as Played") {
                                viewModel.setPlayed(row.episodeID, isPlayed: !isPlayed, actions: episodeActions)
                            }
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(episodeActions.pendingPlayedMutations.contains(row.episodeID))
                            Button("Remove from Queue") {
                                player.removeQueue(row.episodeID)
                            }
                            .accessibilityIdentifier("queue.remove")
                        }
                        .contextMenu {
                            Button {
                                player.playQueued(row.episodeID)
                            } label: {
                                Label("Play Now", systemImage: "play.fill")
                            }
                            if index > 0 {
                                Button {
                                    player.moveQueue(from: index, to: 0)
                                } label: {
                                    Label("Move to Top", systemImage: "arrow.up.to.line")
                                }
                                .accessibilityIdentifier("queue.moveToTop")
                            }
                            Button {
                                viewModel.setPlayed(row.episodeID, isPlayed: !isPlayed, actions: episodeActions)
                            } label: {
                                Label(
                                    isPlayed ? "Mark as Unplayed" : "Mark as Played",
                                    systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle"
                                )
                            }
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(episodeActions.pendingPlayedMutations.contains(row.episodeID))
                            EpisodeDownloadMenuItem(episodeID: row.episodeID)
                            Button {
                                push(AppShellViewModel.EpisodeRoute(episodeID: row.episodeID))
                            } label: {
                                Label("Episode Info", systemImage: "info.circle")
                            }
                            .accessibilityIdentifier("queue.episodeInfo")
                            Button {
                                push(AppShellViewModel.PodcastRoute(feedID: row.episodeID.feedID))
                            } label: {
                                Label("View Podcast", systemImage: "mic")
                            }
                            .accessibilityIdentifier("queue.viewPodcast")
                            Divider()
                            Button(role: .destructive) {
                                player.removeQueue(row.episodeID)
                            } label: {
                                Label("Remove from Queue", systemImage: "text.badge.minus")
                            }
                            .tint(.red)
                            .accessibilityIdentifier("queue.remove")
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                viewModel.setPlayed(row.episodeID, isPlayed: !isPlayed, actions: episodeActions)
                            } label: {
                                Label(isPlayed ? "Unplayed" : "Played",
                                      systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle")
                            }
                            .accessibilityLabel(isPlayed ? "Mark as Unplayed" : "Mark as Played")
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(episodeActions.pendingPlayedMutations.contains(row.episodeID))
                            .tint(isPlayed ? .orange : .green)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                player.removeQueue(row.episodeID)
                            } label: {
                                Label("Remove", systemImage: "text.badge.minus")
                            }
                            .accessibilityLabel("Remove from Queue")
                            .accessibilityIdentifier("queue.remove")
                            .tint(.red)
                        }
                        .listRowInsets(EdgeInsets())
                    }
                    .onMove { source, destination in
                        viewModel.moveQueue(from: source, to: destination, player: player)
                    }
                }
                .environment(\.editMode, $viewModel.editMode)
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .accessibilityIdentifier("queue.list")
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .episodeRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
        .navigationTitle(viewModel.editMode.isEditing ? "Edit Up Next" : "Up Next")
        .navigationBarTitleDisplayMode(viewModel.editMode.isEditing ? .inline : .large)
        .toolbar {
            if viewModel.editMode.isEditing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        viewModel.editMode = .inactive
                    }
                    .accessibilityIdentifier("queue.edit.cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        viewModel.editMode = .inactive
                    }
                    .accessibilityIdentifier("queue.edit.done")
                }
            } else if !player.queue.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            viewModel.editMode = .active
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityIdentifier("queue.reorder")

                        Menu {
                            Button(role: .destructive) {
                                viewModel.confirmingClear = true
                            } label: {
                                Label("Clear Up Next", systemImage: "trash")
                            }
                            .tint(.red)
                            .accessibilityIdentifier("queue.clear")
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityIdentifier("queue.more")
                    }
                }
            }
        }
        // A centered alert, not a confirmation dialog: on iOS 26 that is a popover pointing at the menu button.
        .alert("Clear Up Next?", isPresented: $viewModel.confirmingClear) {
            Button("Clear", role: .destructive) {
                player.clearQueue()
            }
            .accessibilityIdentifier("queue.clear.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every episode from Up Next but keeps the current one.")
        }
        .alert("Couldn’t Update Episode", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}

#if DEBUG
#Preview("Up Next") {
    PreviewHost { _ in
        NavigationStack {
            QueueView()
        }
    }
}

#Preview("Up Next - Empty") {
    PreviewHost(.empty) { _ in
        NavigationStack {
            QueueView()
        }
    }
}
#endif

