import FeedHouseCore
import SwiftUI
import UIKit

struct QueueView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    /// AppShell owns the view model: its toolbar (`QueueToolbar`) lives on the shell so it morphs between tabs.
    init(
        viewModel: QueueViewModel,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(GroupLibrary.self) private var groups
    @Environment(UpNextPlanner.self) private var planner
    @Environment(\.pushNavigationRoute) private var push

    @Bindable private var viewModel: QueueViewModel

    var body: some View {
        // The plan divides the queue once per evaluation; the bar, subtitle and list all read this value.
        let layout = viewModel.planLayout(queue: player.queue, groups: groups, planner: planner)
        let subtitle = viewModel.subtitle(layout: layout)
        // An empty Up Next has nothing for the chips to arrange; their counts (what each group would play) read as
        // hidden queued episodes there. Groups still start from Library, Home and the Groups sheet.
        let bar = groups.groups.isEmpty || viewModel.editMode.isEditing || player.queue.isEmpty
            ? nil
            : viewModel.groupsBar(groups: groups, planner: planner, layout: layout)

        content(layout: layout, subtitle: subtitle, bar: bar)
            .episodeRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
            .navigationTitle(viewModel.editMode.isEditing ? "Edit Up Next" : "Up Next")
            .navigationBarTitleDisplayMode(viewModel.editMode.isEditing ? .inline : .large)
            .sheet(isPresented: $viewModel.showsGroups) {
                GroupsSheet()
            }
            .sheet(isPresented: $viewModel.showsEverythingElseSettings) {
                EverythingElseSettingsView()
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
            .undoToast($viewModel.undoMessage, accessibilityIdentifier: "queue.plan.undoToast") { [viewModel, planner] in
                withAnimation(.snappy) { viewModel.undoClearPlan(planner: planner) }
            }
            .alert("Couldn’t Update Episode", isPresented: $viewModel.markingPlayedFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again.")
            }
    }

    @ViewBuilder
    private func content(layout: QueuePlanLayout, subtitle: String, bar: UpNextGroupsBarModel?) -> some View {
        if layout.isFinished, !viewModel.editMode.isEditing {
            VStack(spacing: 0) {
                subtitleText(subtitle)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                groupsBar(bar)
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        .font(.system(size: 56, weight: .regular))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("You’re caught up")
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(viewModel.caughtUpDescription(names: layout.planNames))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 32)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("queue.caughtUp")
                thenRow(layout: layout)
                    .padding(.top, 16)
                Spacer(minLength: 0)
                if layout.total > 0 {
                    Button {
                        planner.clearPlan()
                    } label: {
                        Text("Show All \(layout.total) \(layout.total == 1 ? "Episode" : "Episodes")")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(AppTheme.primary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                    .accessibilityIdentifier("queue.showAll")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
        } else if player.queue.isEmpty {
            VStack(spacing: 0) {
                groupsBar(bar)
                ContentUnavailableView {
                    Label("Up Next Is Empty", systemImage: "text.line.first.and.arrowtriangle.forward")
                } description: {
                    Text("Episodes you add to Up Next will appear here.")
                } actions: {
                    thenRow(layout: layout)
                        .frame(maxWidth: 420)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("queue.empty")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            queueList(layout: layout, subtitle: subtitle, bar: bar)
        }
    }

    private func subtitleText(_ subtitle: String) -> some View {
        Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("queue.subtitle")
    }

    /// The Then row: what follows the play order, or where new episodes go without one. Always on Up Next.
    private func thenRow(layout: QueuePlanLayout) -> some View {
        PlanEndRow(
            mode: viewModel.thenRowMode(layout: layout, groups: groups),
            stopsAfterPlan: !layout.playsEverythingElse,
            onOpenSettings: { [viewModel] in viewModel.showsEverythingElseSettings = true },
            onChange: { [planner] stops in
                withAnimation(.snappy) { planner.setAfterPlan(stops ? .stop : .playEverythingElse) }
            }
        )
        .equatable()
    }

    private func thenListRow(layout: QueuePlanLayout) -> some View {
        thenRow(layout: layout)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .moveDisabled(true)
    }

    @ViewBuilder
    private func groupsBar(_ model: UpNextGroupsBarModel?) -> some View {
        if let model {
            UpNextGroupsBar(
                model: model,
                // Animated here, not inside the bar: the List's rows move into their sections with the chips.
                onClear: { [viewModel, planner] in withAnimation(.snappy) { viewModel.clearPlan(planner: planner) } },
                onToggle: { [planner] id in withAnimation(.snappy) { planner.togglePlan(id) } },
                onOpenSheet: { [viewModel] in viewModel.showsGroups = true }
            )
            .equatable()
        }
    }

    private func queueList(layout: QueuePlanLayout, subtitle: String, bar: UpNextGroupsBarModel?) -> some View {
        List {
            Section {
                subtitleText(subtitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 10, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            // The bar is the section's pinned header, so it stays under the inline title while the rows scroll.
            if let bar {
                Section {
                    rows(layout: layout)
                } header: {
                    groupsBar(bar)
                        .listRowInsets(EdgeInsets())
                        .textCase(nil)
                        .background { ScrollEdgeElement() }
                }
            } else {
                Section {
                    rows(layout: layout)
                }
            }
        }
        .environment(\.editMode, $viewModel.editMode)
        // The subtitle row is one line of text, shorter than the 44 pt default row.
        .environment(\.defaultMinListRowHeight, 0)
        // The groups bar sits right under the subtitle, as in the design.
        .listSectionSpacing(0)
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("queue.list")
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
    }

    @ViewBuilder
    private func rows(layout: QueuePlanLayout) -> some View {
        // Without a play order the Then row leads the list; with one it follows the sections.
        if !layout.hasPlan {
            thenListRow(layout: layout)
        }
        if !layout.head.isEmpty {
            sectionHeader(
                PlanSectionHeader(
                    title: "Playing Next",
                    meta: layout.headMeta,
                    order: nil,
                    accessibilityIdentifier: "queue.plan.section.playingNext",
                    isPrimary: true
                )
            )
            ForEach(layout.head) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
        ForEach(layout.visibleSections) { section in
            sectionHeader(
                PlanSectionHeader(
                    title: section.name,
                    meta: section.meta,
                    order: section.order,
                    accessibilityIdentifier: "queue.plan.section.\(section.name)"
                )
            )
            ForEach(section.entries) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
        if layout.hasPlan {
            thenListRow(layout: layout)
        }
        if !layout.rest.isEmpty {
            if layout.hasPlan {
                sectionHeader(
                    PlanSectionHeader(
                        title: layout.restTitle,
                        meta: layout.restMeta,
                        order: layout.restOrder,
                        accessibilityIdentifier: layout.stopsAfterPlan
                            ? "queue.plan.section.notInPlan" : "queue.plan.section.everythingElse"
                    )
                )
            }
            // The listener's rows move; Everything else's follow them in the order its rules give.
            ForEach(layout.rest.prefix(layout.movableRestCount)) { entry in
                queueRow(entry, layout: layout, isPlanned: false)
            }
            .onMove { source, destination in
                viewModel.moveRest(
                    from: source, to: destination, rest: Array(layout.rest.prefix(layout.movableRestCount)), player: player
                )
            }
            ForEach(layout.rest.dropFirst(layout.movableRestCount)) { entry in
                queueRow(entry, layout: layout, isPlanned: true)
                    .moveDisabled(true)
            }
        }
    }

    private func sectionHeader(_ header: PlanSectionHeader) -> some View {
        header
            .equatable()
            .padding(.horizontal, 20)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .moveDisabled(true)
    }

    private func queueRow(_ entry: QueueRowEntry, layout: QueuePlanLayout, isPlanned: Bool) -> some View {
        let row = entry.row
        return UpNextEpisodeRow(
            row: row,
            subtitle: viewModel.queueSubtitle(for: row, libraryStore: libraryStore, plan: groups.plan),
            isEditing: viewModel.editMode.isEditing,
            identifier: viewModel.queueIdentifier(for: row.episodeID),
            position: entry.index + 1,
            total: layout.total,
            onPlay: { [player, id = row.episodeID] in player.playQueued(id) }
        )
        .equatable()
        .queueRowActions(
            row,
            at: entry.index,
            isPlayed: viewModel.isPlayed(row.episodeID, libraryStore: libraryStore),
            player: player,
            episodeActions: episodeActions,
            viewModel: viewModel,
            showsDownload: true,
            accessibilityIncludesInfo: false,
            openEpisode: { push(AppShellViewModel.EpisodeRoute(episodeID: row.episodeID)) },
            openPodcast: { push(AppShellViewModel.PodcastRoute(feedID: row.episodeID.feedID)) },
            isPlanned: isPlanned,
            moveFloor: layout.restFloor,
            moveCeiling: layout.restCeiling
        )
        .listRowInsets(EdgeInsets())
    }
}

/// One Up Next row: the episode and its play button. Equatable over what it shows, so rows don't redraw when
/// the list around them does.
private struct UpNextEpisodeRow: View, Equatable {
    let row: QueueRowProjection
    let subtitle: String?
    let isEditing: Bool
    let identifier: String
    let position: Int
    let total: Int
    let onPlay: () -> Void

    nonisolated static func == (lhs: UpNextEpisodeRow, rhs: UpNextEpisodeRow) -> Bool {
        lhs.row == rhs.row && lhs.subtitle == rhs.subtitle && lhs.isEditing == rhs.isEditing
            && lhs.identifier == rhs.identifier && lhs.position == rhs.position && lhs.total == rhs.total
    }

    var body: some View {
        HStack(spacing: 0) {
            EpisodeRow(
                title: row.title,
                subtitle: subtitle,
                artworkURL: row.artworkURL,
                state: .available,
                showsAction: false
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            // A hidden link makes the row open the episode without List adding a disclosure chevron.
            .background {
                if !isEditing {
                    NavigationLink(value: AppShellViewModel.EpisodeRoute(episodeID: row.episodeID)) {
                        EmptyView()
                    }
                    .opacity(0)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(identifier)
            .accessibilityLabel("\(row.title), \(row.podcastTitle)")
            .accessibilityValue("Position \(position) of \(total)")
            .accessibilityHint("Opens episode details.")
            if !isEditing {
                Button(action: onPlay) {
                    EpisodeRowActionLabel(state: .available)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 8)
                .accessibilityLabel("Play \(row.title) now")
                .accessibilityIdentifier("queue.playQueued")
            }
        }
        // The card color goes on the content, not `listRowBackground`: any row background, even
        // nil, draws over List's reorder control in edit mode. Editing drops it, or the handle
        // column would show the default row color beside the card in dark mode.
        .background(isEditing ? Color.clear : Color(uiColor: .secondarySystemGroupedBackground))
    }
}

extension View {
    /// The accessibility actions, context menu and swipe actions shared by Up Next and the player's queue.
    /// Applied inline rather than as a modifier type, so no closure-holding view sits under the player.
    func queueRowActions(
        _ row: QueueRowProjection,
        at index: Int,
        isPlayed: Bool,
        player: PlayerProxy,
        episodeActions: EpisodeActions,
        viewModel: QueueViewModel,
        showsDownload: Bool,
        accessibilityIncludesInfo: Bool,
        openEpisode: @escaping () -> Void,
        openPodcast: @escaping () -> Void,
        isPlanned: Bool = false,
        moveFloor: Int = 0,
        moveCeiling: Int? = nil
    ) -> some View {
        // A plan group's rules order its rows, so they never move; everything else moves below the plan, above
        // Everything else's own rows.
        let canMoveUp = !isPlanned && index > moveFloor
        let canMoveDown = !isPlanned && index < (moveCeiling ?? player.queue.count - 1)
        let isPending = episodeActions.pendingPlayedMutations.contains(row.episodeID)
        let togglePlayed = { viewModel.setPlayed(row.episodeID, isPlayed: !isPlayed, actions: episodeActions) }
        let playedIdentifier = isPlayed ? "queue.markUnplayed" : "queue.markPlayed"
        let playedTitle: LocalizedStringKey = isPlayed ? "Mark as Unplayed" : "Mark as Played"
        let playedImage = isPlayed ? "arrow.counterclockwise" : "checkmark.circle"
        return accessibilityActions {
            Button("Play Now") {
                player.playQueued(row.episodeID)
            }
            if canMoveUp {
                Button("Move to Top") {
                    player.moveQueue(from: index, to: moveFloor)
                }
                .accessibilityIdentifier("queue.moveToTop")
                Button("Move Up") {
                    player.moveQueue(from: index, to: index - 1)
                }
            }
            if canMoveDown {
                Button("Move Down") {
                    player.moveQueue(from: index, to: index + 1)
                }
            }
            Button(playedTitle, action: togglePlayed)
                .accessibilityIdentifier(playedIdentifier)
                .disabled(isPending)
            if accessibilityIncludesInfo {
                Button("Episode Info", action: openEpisode)
                    .accessibilityIdentifier("queue.episodeInfo")
                Button("View Podcast", action: openPodcast)
                    .accessibilityIdentifier("queue.viewPodcast")
            }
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
            if canMoveUp {
                Button {
                    player.moveQueue(from: index, to: moveFloor)
                } label: {
                    Label("Move to Top", systemImage: "arrow.up.to.line")
                }
                .accessibilityIdentifier("queue.moveToTop")
            }
            Button(action: togglePlayed) {
                Label(playedTitle, systemImage: playedImage)
            }
            .accessibilityIdentifier(playedIdentifier)
            .disabled(isPending)
            if showsDownload {
                EpisodeDownloadMenuItem(episodeID: row.episodeID)
            }
            Button(action: openEpisode) {
                Label("Episode Info", systemImage: "info.circle")
            }
            .accessibilityIdentifier("queue.episodeInfo")
            Button(action: openPodcast) {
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
            Button(action: togglePlayed) {
                Label(isPlayed ? "Unplayed" : "Played", systemImage: playedImage)
            }
            .accessibilityLabel(playedTitle)
            .accessibilityIdentifier(playedIdentifier)
            .disabled(isPending)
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
    }
}

/// Registers the pinned groups bar with the list's top scroll-edge effect, so the navigation bar's blur extends down
/// behind the chips and the title and bar read as one surface. It registers only while the bar is pinned: before
/// that, the title and subtitle sit above it and must stay sharp. SwiftUI has no modifier for a List header: this
/// finds the header's reusable view and the collection view and attaches UIKit's container interaction.
private struct ScrollEdgeElement: UIViewRepresentable {
    func makeUIView(context _: Context) -> AttachingView { AttachingView() }
    func updateUIView(_ view: AttachingView, context _: Context) { view.attach() }

    final class AttachingView: UIView {
        private let interaction = UIScrollEdgeElementContainerInteraction()
        private weak var header: UICollectionReusableView?
        private weak var scrollView: UICollectionView?
        private var offsetObservation: NSKeyValueObservation?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            interaction.edge = .top
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        func attach() {
            var foundHeader: UICollectionReusableView?
            var view = superview
            while let current = view {
                if foundHeader == nil, let reusable = current as? UICollectionReusableView { foundHeader = reusable }
                if let collectionView = current as? UICollectionView {
                    guard let foundHeader else { return }
                    if interaction.view !== foundHeader {
                        interaction.view?.removeInteraction(interaction)
                        foundHeader.addInteraction(interaction)
                    }
                    header = foundHeader
                    if scrollView !== collectionView {
                        scrollView = collectionView
                        offsetObservation = collectionView.observe(\.contentOffset) { [weak self] _, _ in
                            MainActor.assumeIsolated { self?.updatePinned() }
                        }
                    }
                    updatePinned()
                    return
                }
                view = current.superview
            }
        }

        /// Pinned once the header's resting place has scrolled up to the visible top, where the list holds it.
        private func updatePinned() {
            guard let header, let scrollView else { return }
            let visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let isPinned = header.frame.minY <= visibleTop + 0.5
            let target = isPinned ? scrollView : nil
            if interaction.scrollView !== target { interaction.scrollView = target }
        }
    }
}

/// Up Next's root toolbar: ⋯ (Edit, Clear Play Order, Clear), or Cancel and Done while editing. AppShell hosts it
/// so the glass morphs between tabs and between editing and not.
struct QueueToolbar: ToolbarContent {
    let viewModel: QueueViewModel

    @Environment(PlayerProxy.self) private var player
    @Environment(GroupLibrary.self) private var groups
    @Environment(UpNextPlanner.self) private var planner

    var body: some ToolbarContent {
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
                Menu {
                    Button {
                        viewModel.editMode = .active
                    } label: {
                        Label("Edit Up Next", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("queue.reorder")
                    if groups.plan.groupIDs.contains(where: { groups.group(id: $0) != nil }) {
                        Button {
                            withAnimation(.snappy) { viewModel.clearPlan(planner: planner) }
                        } label: {
                            Label("Clear Play Order", systemImage: "xmark.circle")
                        }
                        .accessibilityIdentifier("queue.clearPlan")
                    }
                    Divider()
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
                .accessibilityLabel("More")
                .accessibilityIdentifier("queue.more")
            }
        }
    }
}

#if DEBUG
#Preview("Up Next") {
    @Previewable @State var viewModel = QueueViewModel()
    PreviewHost { _ in
        NavigationStack {
            QueueView(viewModel: viewModel)
                .toolbar { QueueToolbar(viewModel: viewModel) }
        }
    }
}

#Preview("Up Next - Empty") {
    @Previewable @State var viewModel = QueueViewModel()
    PreviewHost(.empty) { _ in
        NavigationStack {
            QueueView(viewModel: viewModel)
                .toolbar { QueueToolbar(viewModel: viewModel) }
        }
    }
}
#endif
