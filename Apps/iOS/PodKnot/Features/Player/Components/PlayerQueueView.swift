import PodKnotCore
import SwiftUI

struct PlayerQueueView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeActions.self) private var episodeActions

    let player: PlayerProxy
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void

    @State private var viewModel = PlayerQueueViewModel()

    var body: some View {
        VStack(spacing: 0) {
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
        .alert("Clear Up Next?", isPresented: $viewModel.confirmingClear) {
            Button("Clear", role: .destructive) {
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
            Label(isPlayed ? "Unplayed" : "Played",
                  systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle")
        }
        .accessibilityLabel(isPlayed ? "Mark as Unplayed" : "Mark as Played")
        .accessibilityIdentifier(isPlayed ? "queue.markUnplayed" : "queue.markPlayed")
        .disabled(episodeActions.pendingPlayedMutations.contains(row.episodeID))
        .tint(isPlayed ? .orange : .green)
    }

    private func queueRemovalSwipeAction(for row: QueueRowProjection) -> some View {
        Button(role: .destructive) {
            viewModel.removeQueue(row.episodeID, on: player)
        } label: {
            Label("Remove", systemImage: "text.badge.minus")
        }
        .accessibilityLabel("Remove from Queue")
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


/// The current episode heading the queue and chapter panels. The artwork is a
/// slot: the player's single persistent artwork settles into `artworkFrame`,
/// so the header keeps it top-aligned at a fixed place below the grabber.
struct PlayerPanelHeader: View {
    static let artworkSide: CGFloat = 56
    private static let horizontalPadding: CGFloat = 20
    private static let verticalPadding: CGFloat = 12

    static func artworkFrame(below grabberHeight: CGFloat) -> CGRect {
        CGRect(
            x: horizontalPadding,
            y: grabberHeight + verticalPadding,
            width: artworkSide,
            height: artworkSide
        )
    }

    let prepared: PreparedSnapshot
    let closeIdentifier: String
    let closeLabel: String
    let markerIdentifier: String?
    let onCollapse: () -> Void

    var body: some View {
        Button(action: onCollapse) {
            HStack(alignment: .top, spacing: 12) {
                Color.clear
                    .frame(width: Self.artworkSide, height: Self.artworkSide)
                    .background {
                        PlayerMorphEndpointProbe(endpoint: .expandedArtwork)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    FadingMultilineText(title: prepared.title)
                    Text(prepared.podcastTitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(minHeight: Self.artworkSide)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: Self.artworkSide)
            }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, Self.verticalPadding)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(closeIdentifier)
        .accessibilityLabel(closeLabel)
        .background {
            if let markerIdentifier {
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier(markerIdentifier)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Resolves the active chapter on each clock tick and hands the list only the index, so the list rebuilds when
/// the chapter changes rather than twice a second.
struct PlayerChaptersView: View {
    let player: PlayerProxy
    let prepared: PreparedSnapshot
    let chapters: [Chapter]
    let onCollapse: () -> Void
    @State private var collapse = ChapterCollapseAction()

    var body: some View {
        let isCurrent = player.clock.identity == prepared.identity
        // The list skips rebuilds between chapter changes, so it calls the latest action through the box
        // rather than keeping the closure it was first built with.
        let _ = collapse.run = onCollapse
        PlayerChaptersList(
            player: player,
            prepared: prepared,
            chapters: chapters,
            isCurrent: isCurrent,
            activeIndex: isCurrent ? chapters.lastIndex { $0.startTime <= player.clock.position } ?? 0 : 0,
            collapse: collapse
        )
        .equatable()
    }
}

/// Holds the chapters panel's collapse action so the list always calls the current one.
@MainActor
private final class ChapterCollapseAction {
    var run: () -> Void = {}
}

private struct PlayerChaptersList: View, Equatable {
    let player: PlayerProxy
    let prepared: PreparedSnapshot
    let chapters: [Chapter]
    let isCurrent: Bool
    let activeIndex: Int
    let collapse: ChapterCollapseAction

    /// Only what the list shows is compared; the player and the action box are the same objects throughout.
    nonisolated static func == (lhs: PlayerChaptersList, rhs: PlayerChaptersList) -> Bool {
        lhs.prepared.identity == rhs.prepared.identity && lhs.chapters == rhs.chapters
            && lhs.isCurrent == rhs.isCurrent && lhs.activeIndex == rhs.activeIndex
    }

    var body: some View {
        VStack(spacing: 0) {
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
        let active = isCurrent && index == activeIndex
        return Button {
            guard player.playback.identity == prepared.identity else { return }
            player.seek(to: chapter.startTime)
            if player.playback.state == .paused {
                player.resumePlayback()
            }
            collapse.run()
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
            onCollapse: {}
        )
    }
}
#endif
