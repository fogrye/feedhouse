import FeedHouseCore
import SwiftUI

struct PlayerQueueView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(GroupLibrary.self) private var groups
    @Environment(UpNextPlanner.self) private var planner

    let player: PlayerProxy
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void

    @State private var viewModel = QueueViewModel()

    var body: some View {
        let layout = viewModel.planLayout(queue: player.queue, groups: groups, planner: planner)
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
                    rows(layout)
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
        .undoToast($viewModel.undoMessage, accessibilityIdentifier: "player.queue.undoToast") { [viewModel, planner] in
            withAnimation(.snappy) { viewModel.undo(planner: planner) }
        }
        .alert("Couldn’t Update Episode Status", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}

private extension PlayerQueueView {

    @ViewBuilder
    private var queueHeader: some View {
        if player.queue.isEmpty {
            HStack(spacing: 8) {
                Text("Up Next")
                    .font(.title3.weight(.semibold))
                Text("0")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .textCase(nil)
            .playerPanelTitleBar()
        } else {
            PlayerPlanHeader(
                count: player.queue.count,
                onClear: { [viewModel, player, planner] in
                    withAnimation(.snappy) { viewModel.clearUpNext(player: player, planner: planner) }
                }
            )
            .equatable()
        }
    }

    @ViewBuilder
    private func rows(_ layout: QueuePlanLayout) -> some View {
        // Without a play order the Then row leads the list; with one it follows the sections.
        if !layout.hasPlan {
            thenRow(layout)
        }
        if !layout.head.isEmpty {
            PlayerGroupHeader(
                title: "Playing Next",
                meta: layout.headShortMeta,
                order: nil,
                accessibilityIdentifier: "player.queue.section.playingNext",
                isPrimary: true
            )
            .equatable()
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .moveDisabled(true)
            ForEach(layout.head) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
        ForEach(layout.visibleSections) { section in
            PlayerGroupHeader(
                title: section.name,
                meta: section.shortMeta,
                order: section.order,
                accessibilityIdentifier: "player.queue.section.\(section.name)"
            )
            .equatable()
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .moveDisabled(true)
            ForEach(section.entries) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
        if !layout.own.isEmpty {
            if layout.showsOwnershipHeaders {
                PlayerGroupHeader(
                    title: QueuePlanLayout.ownTitle,
                    meta: layout.ownShortMeta,
                    order: layout.ownOrder,
                    accessibilityIdentifier: "player.queue.section.addedByYou",
                    isPrimary: !layout.hasPlan
                )
                .equatable()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .moveDisabled(true)
            }
            ForEach(layout.own) { entry in
                queueRow(entry, layout: layout, isPlanned: false)
            }
            .onMove { source, destination in
                viewModel.moveRest(from: source, to: destination, rest: layout.own, player: player)
            }
        }
        if layout.hasPlan {
            thenRow(layout)
        }
        if !layout.automatic.isEmpty {
            PlayerGroupHeader(
                title: layout.automaticTitle,
                meta: layout.automaticShortMeta,
                order: layout.automaticOrder,
                accessibilityIdentifier: layout.hasPlan
                    ? "player.queue.section.everythingElse" : "player.queue.section.newEpisodes",
                isPrimary: !layout.hasPlan
            )
            .equatable()
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .moveDisabled(true)
            ForEach(layout.automatic) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
    }

    /// The Then row, compact: what follows the play order, or where new episodes go without one.
    private func thenRow(_ layout: QueuePlanLayout) -> some View {
        PlanEndRow(
            mode: viewModel.thenRowMode(layout: layout, groups: groups),
            stopsAfterPlan: !layout.playsEverythingElse,
            isCompact: true,
            accessibilityIdentifier: "player.queue.after",
            onChange: { [planner] stops in
                withAnimation(.snappy) { planner.setAfterPlan(stops ? .stop : .playEverythingElse) }
            }
        )
        .equatable()
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .moveDisabled(true)
    }

    private func queueRow(_ entry: QueueRowEntry, layout: QueuePlanLayout, isPlanned: Bool) -> some View {
        let row = entry.row
        return queueRowContent(row, showsHandle: !isPlanned)
            .accessibilityIdentifier(viewModel.queueIdentifier(for: row.episodeID))
            .accessibilityLabel("\(row.title), \(row.podcastTitle)")
            .accessibilityValue("Position \(entry.index + 1) of \(layout.total)")
            .accessibilityHint("Plays this episode.")
            .queueRowActions(
                row,
                at: entry.index,
                isPlayed: viewModel.isPlayed(row.episodeID, libraryStore: libraryStore),
                player: player,
                episodeActions: episodeActions,
                viewModel: viewModel,
                showsDownload: false,
                accessibilityIncludesInfo: true,
                openEpisode: { onOpenEpisode(row.episodeID, false) },
                openPodcast: { onOpenPodcast(row.episodeID.feedID) },
                planner: planner,
                isPlanned: isPlanned,
                moveFloor: layout.ownFloor,
                moveCeiling: layout.ownCeiling
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden, edges: .top)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 72 }
            .listRowSeparator(entry.index == layout.total - 1 ? .hidden : .visible, edges: .bottom)
    }

    /// "Player/Queue Row/Compact": 52 pt, 40 pt artwork, title and "Podcast · duration". The drag handle is drawn
    /// only for rows that can move: plan rows are ordered by their group's rules.
    private func queueRowContent(_ row: QueueRowProjection, showsHandle: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                player.playQueued(row.episodeID)
            } label: {
                HStack(spacing: 12) {
                    if let artworkURL = row.artworkURL {
                        ArtworkView(
                            url: artworkURL,
                            size: 40,
                            accessibilityLabel: "Artwork for \(row.title)"
                        )
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let subtitle = viewModel.queueSubtitle(
                            for: row, libraryStore: libraryStore, planner: planner, plan: groups.plan
                        ) {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 20)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsHandle {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: 12, height: 1).accessibilityHidden(true)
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
                    .foregroundStyle(AppTheme.labelAccent)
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

extension View {
    /// The title row under `PlayerPanelHeader` in the queue and chapter panels: one fixed height so both panels
    /// leave their lists the same room. A taller trailing control (Clear's 44 pt target) overflows it rather
    /// than growing the row.
    func playerPanelTitleBar() -> some View {
        frame(height: 30)
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            && lhs.prepared.adMarks == rhs.prepared.adMarks
            && lhs.isCurrent == rhs.isCurrent && lhs.activeIndex == rhs.activeIndex
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Chapters")
                    .font(.title3.weight(.semibold))
                Text("\(activeIndex + 1) of \(chapters.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chapters.activeCount")
                Spacer()
            }
            .playerPanelTitleBar()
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
                        scroll.scrollTo(Self.scrollTarget(for: activeIndex), anchor: .top)
                    }
                }
                .onChange(of: activeIndex) { _, index in
                    withAnimation { scroll.scrollTo(Self.scrollTarget(for: index), anchor: .top) }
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

    /// The row pinned to the top: the active chapter follows at most `previousChaptersShown` earlier ones, so the
    /// listener sees what came before without the active chapter drifting to the middle.
    static let previousChaptersShown = 2

    static func scrollTarget(for activeIndex: Int) -> Int {
        max(0, activeIndex - previousChaptersShown)
    }

    private func chapterRow(_ index: Int) -> some View {
        let chapter = chapters[index]
        let active = isCurrent && index == activeIndex
        let ad = ChapterAdLabel.summary(
            chapters: chapters, index: index, duration: prepared.duration, marks: prepared.adMarks
        )
        return Button {
            guard player.playback.identity == prepared.identity else { return }
            player.seek(to: chapter.startTime)
            if player.playback.state == .paused {
                player.resumePlayback()
            }
            collapse.run()
        } label: {
            ChapterRowContent(chapter: chapter, active: active, layout: .player, ad: ad, showsAdInline: false)
        }
        .buttonStyle(.plain)
        .disabled(player.playback.identity != prepared.identity || player.playback.state == .failed)
        .accessibilityIdentifier("player.chapter.\(index)")
        .accessibilityLabel("Chapter \(index + 1), \(chapter.title), \(PlaybackProgressFormat.time(chapter.startTime))")
        .accessibilityValue(active ? (player.playback.state == .playing ? "Playing" : "Current chapter") : "")
        .accessibilityHint("Seeks to this chapter and plays it.")
        .overlay(alignment: .trailing) {
            if let ad {
                ChapterAdLabel(summary: ad, identifier: "player.chapter.\(index).ad")
                    .padding(.trailing, 20)
                    .allowsHitTesting(false)
            }
        }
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
