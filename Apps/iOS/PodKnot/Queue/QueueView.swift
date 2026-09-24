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

    @State private var editMode: EditMode = .inactive
    @State private var confirmingClear = false
    @State private var markingPlayedFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []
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
                    Text(editMode.isEditing ? "Drag items to reorder" : queueCount)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    ForEach(
                        Array(player.queue.enumerated()),
                        id: \.element.episodeID
                    ) { index, row in
                        let isPlayed = isPlayed(row.episodeID)

                        HStack(spacing: 0) {
                            Button {
                                player.playQueued(row.episodeID)
                            } label: {
                                EpisodeRow(
                                    title: row.title,
                                    subtitle: queueSubtitle(for: row.episodeID),
                                    artworkURL: row.artworkURL,
                                    state: .queued,
                                    showsAction: false
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(queueIdentifier(for: row.episodeID))
                            .accessibilityLabel("\(row.title), \(row.podcastTitle)")
                            .accessibilityValue("Position \(index + 1) of \(player.queue.count)")
                            .accessibilityHint("Plays this episode now.")
                            if !editMode.isEditing {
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
                                .foregroundStyle(Color.accentColor)
                                .accessibilityLabel("Play \(row.title) now")
                                .accessibilityIdentifier("queue.playQueued")
                            }
                        }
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
                                setPlayed(row.episodeID, isPlayed: !isPlayed)
                            }
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(pendingPlayedMutations.contains(row.episodeID))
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
                                setPlayed(row.episodeID, isPlayed: !isPlayed)
                            } label: {
                                Label(
                                    isPlayed ? "Mark as Unplayed" : "Mark as Played",
                                    systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle"
                                )
                            }
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(pendingPlayedMutations.contains(row.episodeID))
                            NavigationLink {
                                EpisodeDetailView(
                                    episodeID: row.episodeID,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            } label: {
                                Label("Episode Info", systemImage: "info.circle")
                            }
                            .accessibilityIdentifier("queue.episodeInfo")
                            NavigationLink {
                                PodcastDetailView(
                                    feedID: row.episodeID.feedID,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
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
                                setPlayed(row.episodeID, isPlayed: !isPlayed)
                            } label: {
                                Label(
                                    isPlayed ? "Mark as Unplayed" : "Mark as Played",
                                    systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle"
                                )
                            }
                            .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
                            .disabled(pendingPlayedMutations.contains(row.episodeID))
                            .tint(isPlayed ? .orange : .green)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                player.removeQueue(row.episodeID)
                            } label: {
                                Label("Remove from Queue", systemImage: "text.badge.minus")
                            }
                            .accessibilityIdentifier("queue.remove")
                            .tint(.red)
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                    .onMove(perform: moveQueue)
                }
                .environment(\.editMode, $editMode)
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .accessibilityIdentifier("queue.list")
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .navigationTitle(editMode.isEditing ? "Edit Up Next" : "Up Next")
        .navigationBarTitleDisplayMode(editMode.isEditing ? .inline : .large)
        .toolbar {
            if editMode.isEditing {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        editMode = .inactive
                    }
                    .accessibilityIdentifier("queue.edit.cancel")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        editMode = .inactive
                    }
                    .accessibilityIdentifier("queue.edit.done")
                }
            } else if !player.queue.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button {
                            editMode = .active
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .accessibilityIdentifier("queue.reorder")

                        Menu {
                            Button(role: .destructive) {
                                confirmingClear = true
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
        .confirmationDialog(
            "Clear Up Next?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                player.clearQueue()
            } label: {
                Label("Clear Up Next", systemImage: "trash")
            }
            .accessibilityIdentifier("queue.clear.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every episode from Up Next but keeps the current one.")
        }
        .alert("Couldn’t Update Episode", isPresented: $markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}

private extension QueueView {
    var queueCount: String {
        "\(player.queue.count) \(player.queue.count == 1 ? "episode" : "episodes") in Up Next"
    }

    func queueSubtitle(for episodeID: EpisodeID) -> String? {
        guard let episode = libraryStore.episode(id: episodeID) else { return nil }
        return EpisodeRowPresentation.dateAndDuration(episode, episode.duration)
    }

    func isPlayed(_ episodeID: EpisodeID) -> Bool {
        guard let episode = libraryStore.episode(id: episodeID) else {
            return false
        }
        return ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: isPlayed)
                if isPlayed {
                    player.removeQueue(episodeID)
                }
            } catch {
                markingPlayedFailed = true
            }
        }
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        guard let index = source.first else {
            return
        }
        let target = destination > index ? destination - 1 : destination
        guard target != index else {
            return
        }
        player.moveQueue(from: index, to: target)
    }

    func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
