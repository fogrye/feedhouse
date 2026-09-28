import PodKnotCore
import SwiftUI

struct PlayerQueueView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeActions.self) private var episodeActions

    let player: PlayerProxy
    let prepared: PreparedSnapshot
    let onMinimize: () -> Void
    let onCollapseQueue: () -> Void
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void

    @State private var viewModel = PlayerQueueViewModel()

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onMinimize) {
                Capsule()
                    .fill(.primary.opacity(0.55))
                    .frame(width: 36, height: 5)
                    .frame(width: 44, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.grabber")
            .accessibilityLabel("Minimize player")
            .frame(maxWidth: .infinity)

            currentEpisode
            queueHeader
            Divider()
                .padding(.horizontal, 16)
                .accessibilityHidden(true)

            if player.queue.isEmpty {
                Spacer(minLength: 0)
                ContentUnavailableView(
                    "Up Next Is Empty",
                    systemImage: "text.line.first.and.arrowtriangle.forward",
                    description: Text("Episodes you add will appear here.")
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("queue.empty")
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.element.episodeID) { index, row in
                        queueRow(row, at: index)
                            .listRowSeparator(.hidden, edges: .top)
                            .listRowSeparator(index == player.queue.count - 1 ? .hidden : .visible, edges: .bottom)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("queue.list")
            }
        }
        .background {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("player.queue.expanded")
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .confirmationDialog(
            "Clear Up Next?",
            isPresented: $viewModel.confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear Up Next", systemImage: "trash", role: .destructive) {
                viewModel.clearQueue(on: player)
            }
            .accessibilityIdentifier("queue.clear.confirm")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every upcoming episode but keeps the current one.")
        }
        .alert("Couldn’t Update Episode Status", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}

private extension PlayerQueueView {

    private var queueHeader: some View {
        HStack {
            Text("Up Next")
                .font(.title3.weight(.semibold))
            Text("\(player.queue.count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            if !player.queue.isEmpty {
                Button("Clear", systemImage: "trash", role: .destructive) {
                    viewModel.confirmingClear = true
                }
                .tint(.red)
                .accessibilityIdentifier("player.queue.clear")
            }
        }
        .textCase(nil)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var currentEpisode: some View {
        Button(action: onCollapseQueue) {
            HStack(spacing: 12) {
                PreparedArtworkView(prepared: prepared, cornerRadius: 12)
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    FadingMultilineText(title: prepared.title)
                    Text(prepared.podcastTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("queue.close")
        .accessibilityLabel("Close Up Next")
        .background {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("queue.current")
                .allowsHitTesting(false)
        }
    }

    private func queueRow(_ row: QueueRowProjection, at index: Int) -> some View {
        let isPlayed = viewModel.isPlayed(row.episodeID, in: libraryStore)

        return queueRowContent(row, at: index)
            .accessibilityIdentifier(viewModel.queueIdentifier(for: row.episodeID))
            .accessibilityLabel("\(row.title), \(row.podcastTitle)")
            .accessibilityValue("Position \(index + 1) of \(player.queue.count)")
            .accessibilityHint("Plays this episode.")
            .accessibilityActions {
                queueAccessibilityActions(for: row, at: index, isPlayed: isPlayed)
            }
            .contextMenu {
                queueContextMenu(for: row, at: index, isPlayed: isPlayed)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                queuePlayedSwipeAction(for: row, isPlayed: isPlayed)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                queueRemovalSwipeAction(for: row)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func queueAccessibilityActions(
        for row: QueueRowProjection,
        at index: Int,
        isPlayed: Bool
    ) -> some View {
        Button("Play Now") {
            viewModel.playQueued(row.episodeID, on: player)
        }
        if index > 0 {
            Button("Move to Top") {
                viewModel.moveQueue(from: index, to: 0, on: player)
            }
            .accessibilityIdentifier("queue.moveToTop")
            Button("Move Up") {
                viewModel.moveQueue(from: index, to: index - 1, on: player)
            }
        }
        if index < player.queue.count - 1 {
            Button("Move Down") {
                viewModel.moveQueue(from: index, to: index + 1, on: player)
            }
        }
        Button(isPlayed ? "Mark as Unplayed" : "Mark as Played") {
            viewModel.setPlayed(row.episodeID, isPlayed: !isPlayed, actions: episodeActions)
        }
        .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
        .disabled(episodeActions.pendingPlayedMutations.contains(row.episodeID))
        Button("Episode Info") {
            onOpenEpisode(row.episodeID, false)
        }
        .accessibilityIdentifier("queue.episodeInfo")
        Button("View Podcast") {
            onOpenPodcast(row.episodeID.feedID)
        }
        .accessibilityIdentifier("queue.viewPodcast")
        Button("Remove from Queue") {
            viewModel.removeQueue(row.episodeID, on: player)
        }
        .accessibilityIdentifier("queue.remove")
    }

    @ViewBuilder
    private func queueContextMenu(
        for row: QueueRowProjection,
        at index: Int,
        isPlayed: Bool
    ) -> some View {
        Button {
            viewModel.playQueued(row.episodeID, on: player)
        } label: {
            Label("Play Now", systemImage: "play.fill")
        }
        if index > 0 {
            Button {
                viewModel.moveQueue(from: index, to: 0, on: player)
            } label: {
                Label("Move to Top", systemImage: "arrow.up.to.line")
            }
            .accessibilityIdentifier("queue.moveToTop")
        }
        queueEpisodeActions(for: row, isPlayed: isPlayed)
        Divider()
        Button(role: .destructive) {
            viewModel.removeQueue(row.episodeID, on: player)
        } label: {
            Label("Remove from Queue", systemImage: "text.badge.minus")
        }
        .tint(.red)
        .accessibilityIdentifier("queue.remove")
    }

    @ViewBuilder
    private func queueEpisodeActions(for row: QueueRowProjection, isPlayed: Bool) -> some View {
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
        Button {
            onOpenEpisode(row.episodeID, false)
        } label: {
            Label("Episode Info", systemImage: "info.circle")
        }
        .accessibilityIdentifier("queue.episodeInfo")
        Button {
            onOpenPodcast(row.episodeID.feedID)
        } label: {
            Label("View Podcast", systemImage: "mic")
        }
        .accessibilityIdentifier("queue.viewPodcast")
    }

    private func queuePlayedSwipeAction(for row: QueueRowProjection, isPlayed: Bool) -> some View {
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
        .tint(isPlayed ? .orange : .green)
    }

    private func queueRemovalSwipeAction(for row: QueueRowProjection) -> some View {
        Button(role: .destructive) {
            viewModel.removeQueue(row.episodeID, on: player)
        } label: {
            Label("Remove from Queue", systemImage: "text.badge.minus")
        }
        .accessibilityIdentifier("queue.remove")
        .tint(.red)
    }

    private func queueRowContent(_ row: QueueRowProjection, at index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                viewModel.playQueued(row.episodeID, on: player)
            } label: {
                EpisodeRow(
                    title: row.title,
                    subtitle: viewModel.subtitle(for: row.episodeID, in: libraryStore),
                    artworkURL: row.artworkURL,
                    state: .queued,
                    showsAction: false
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .frame(width: 44, height: 44)
                .draggable(viewModel.queueIdentifier(for: row.episodeID))
                .dropDestination(for: String.self) { items, _ in
                    return viewModel.moveQueueItem(items.first, to: index, on: player)
                }
        }
    }
}


struct PlayerChaptersView: View {
    let player: PlayerProxy
    let prepared: PreparedSnapshot
    let chapters: [Chapter]
    let onMinimize: () -> Void
    let onCollapse: () -> Void

    private var activeIndex: Int {
        guard player.clock.identity == prepared.identity else { return 0 }
        return chapters.lastIndex { $0.startTime <= player.clock.position } ?? 0
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onMinimize) {
                Capsule()
                    .fill(.primary.opacity(0.55))
                    .frame(width: 36, height: 5)
                    .frame(width: 44, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.grabber")
            .accessibilityLabel("Minimize player")
            .frame(maxWidth: .infinity)

            Button(action: onCollapse) {
                HStack(spacing: 12) {
                    PreparedArtworkView(prepared: prepared, cornerRadius: 12)
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        FadingMultilineText(title: prepared.title)
                        Text(prepared.podcastTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 44, height: 44)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chapters.close")
            .accessibilityLabel("Close Chapters")

            HStack {
                Text("Chapters")
                    .font(.title3.weight(.semibold))
                Text("\(activeIndex + 1) of \(chapters.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chapters.activeCount")
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            Divider()
                .padding(.horizontal, 16)
                .accessibilityHidden(true)

            ScrollViewReader { scroll in
                List {
                    ForEach(chapters.indices, id: \.self) { index in
                        chapterRow(index)
                            .id(index)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden, edges: .top)
                            .listRowSeparator(index == chapters.count - 1 ? .hidden : .visible, edges: .bottom)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("chapters.list")
                .onAppear {
                    Task { @MainActor in
                        await Task.yield()
                        scroll.scrollTo(activeIndex, anchor: .center)
                    }
                }
                .onChange(of: activeIndex) { _, index in
                    withAnimation { scroll.scrollTo(index, anchor: .center) }
                }
            }
        }
        .background {
            Color.clear
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("player.chapters.expanded")
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func chapterRow(_ index: Int) -> some View {
        let chapter = chapters[index]
        let active = player.clock.identity == prepared.identity && index == activeIndex
        return Button {
            guard player.playback.identity == prepared.identity else { return }
            player.seek(to: chapter.startTime)
            if player.playback.state == .paused {
                player.resumePlayback()
            }
            onCollapse()
        } label: {
            ChapterRowContent(chapter: chapter, active: active, layout: .player)
        }
        .buttonStyle(.plain)
        .disabled(player.playback.identity != prepared.identity || player.playback.state == .failed)
        .accessibilityIdentifier("player.chapter.\(index)")
        .accessibilityLabel("Chapter \(index + 1), \(chapter.title), \(PlaybackProgressFormat.time(chapter.startTime))")
        .accessibilityValue(active ? (player.playback.state == .playing ? "Playing" : "Current chapter") : "")
        .accessibilityHint("Seeks to this chapter and plays it.")
    }
}

#if DEBUG
#Preview("Player Queue") {
    PreviewHost { context in
        PlayerQueueView(
            player: context.player,
            prepared: context.prepared,
            onMinimize: {},
            onCollapseQueue: {},
            onOpenEpisode: { _, _ in },
            onOpenPodcast: { _ in }
        )
    }
}

#Preview("Player Chapters") {
    PreviewHost { context in
        PlayerChaptersView(
            player: context.player,
            prepared: context.prepared,
            chapters: context.episode.chapters,
            onMinimize: {},
            onCollapse: {}
        )
    }
}
#endif
