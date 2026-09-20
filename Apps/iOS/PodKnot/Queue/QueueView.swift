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

    @State private var confirmingClear = false

    var body: some View {
        Group {
            if player.prepared == nil && player.queue.isEmpty {
                ContentUnavailableView(
                    "Up Next Is Empty",
                    systemImage: "text.line.first.and.arrowtriangle.forward",
                    description: Text("Episodes you queue will appear here.")
                )
                .accessibilityIdentifier("queue.empty")
            } else {
                List {
                    Text(
                        "\(player.queue.count) " +
                            "\(player.queue.count == 1 ? "episode" : "episodes") queued"
                    )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                    if let prepared = player.prepared {
                        EpisodeRow(
                            title: prepared.title,
                            subtitle: currentSubtitle(for: prepared),
                            artworkURL: prepared.artworkURL,
                            state: currentState(for: prepared)
                        )
                        .accessibilityIdentifier("queue.current")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }

                    ForEach(
                        Array(player.queue.enumerated()),
                        id: \.element.episodeID
                    ) { index, row in
                        Button {
                            player.playQueued(row.episodeID)
                        } label: {
                            EpisodeRow(
                                title: row.title,
                                subtitle: queueSubtitle(for: row.episodeID),
                                artworkURL: row.artworkURL,
                                state: .queued
                            )
                        }
                        .accessibilityIdentifier(queueIdentifier(for: row.episodeID))
                        .accessibilityLabel("\(row.title), \(row.podcastTitle)")
                        .accessibilityValue("Position \(index + 1) of \(player.queue.count)")
                        .accessibilityHint("Plays this episode.")
                        .accessibilityActions {
                            if index > 0 {
                                Button("Move Up") {
                                    player.moveQueue(from: index, to: index - 1)
                                }
                            }
                            if index < player.queue.count - 1 {
                                Button("Move Down") {
                                    player.moveQueue(from: index, to: index + 1)
                                }
                            }
                            Button("Remove from Queue") {
                                player.removeQueue(row.episodeID)
                            }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) {
                                player.removeQueue(row.episodeID)
                            }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                    .onMove(perform: moveQueue)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
                .accessibilityIdentifier("queue.list")
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .navigationTitle("Up Next")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if !player.queue.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", role: .destructive) {
                        confirmingClear = true
                    }
                    .accessibilityIdentifier("queue.clear")
                }
            }
        }
        .confirmationDialog(
            "Clear Up Next?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear Up Next", role: .destructive) {
                player.clearQueue()
            }
            .accessibilityIdentifier("queue.clear.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every upcoming episode but keeps the current one.")
        }
    }

    private func currentState(for prepared: PreparedSnapshot) -> EpisodeRowState {
        let progress = normalizedClockProgress(for: prepared)
        return player.playback.state == .playing
            ? .playing(progress: progress)
            : .inProgress(progress: progress)
    }

    private func currentSubtitle(for prepared: PreparedSnapshot) -> String {
        let isPlaying = player.playback.state == .playing
        guard let remaining = remainingTime(for: prepared) else {
            return isPlaying ? "Playing" : "In progress"
        }
        if isPlaying {
            return "Playing · \(durationText(remaining)) remaining"
        }
        let played = max(0, player.clock.position)
        return "\(durationText(played)) played · \(durationText(remaining)) remaining"
    }

    private func normalizedClockProgress(for prepared: PreparedSnapshot) -> Double {
        guard let duration = prepared.duration ?? player.playback.duration,
              duration.isFinite,
              duration > 0,
              player.clock.identity == prepared.identity
        else {
            return 0
        }
        return min(max(player.clock.position / duration, 0), 1)
    }

    private func remainingTime(for prepared: PreparedSnapshot) -> TimeInterval? {
        guard let duration = prepared.duration ?? player.playback.duration,
              duration.isFinite,
              duration > 0,
              player.clock.identity == prepared.identity
        else {
            return nil
        }
        return max(0, duration - player.clock.position)
    }

    private func queueSubtitle(for episodeID: EpisodeID) -> String {
        guard let duration = libraryStore.episode(id: episodeID)?.duration,
              duration.isFinite,
              duration > 0
        else {
            return "Queued"
        }
        return "Queued · \(durationText(duration))"
    }

    private func durationText(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    private func moveQueue(from source: IndexSet, to destination: Int) {
        guard let index = source.first else {
            return
        }
        let target = destination > index ? destination - 1 : destination
        guard target != index else {
            return
        }
        player.moveQueue(from: index, to: target)
    }

    private func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
