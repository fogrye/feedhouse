import FeedHouseCore
import SwiftUI

struct HistoryView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.setPlaybackDockHidden) private var setDockHidden
    @State private var viewModel = HistoryViewModel()
    @State private var hidesTitleBar = false
    @State private var isClosingSearch = false

    var body: some View {
        let current = player.playback.identity?.episodeID
        let content = viewModel.content(in: libraryStore, current: current)
        let hasHistory = content.hasHistory
        let sections = content.sections
        let queued = Set(player.queue.map(\.episodeID))
        // A List, so rows are cells whose context menu preview stays put while the finger slides into the menu.
        List {
            if hasHistory {
                filterPicker
                    .plainListRow()
                if sections.isEmpty {
                    Group {
                        if viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            emptyFilter
                        } else {
                            ContentUnavailableView.search(text: viewModel.searchText)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 72)
                    .plainListRow()
                }
                // A Section per day keeps rows lazy: List builds only the cells on screen.
                ForEach(sections) { section in
                    Section {
                        Text(section.title)
                            .font(.body)
                            .foregroundStyle(Color(uiColor: .label))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, 24)
                            .padding(.bottom, 12)
                            .accessibilityAddTraits(.isHeader)
                            .plainListRow()
                        ForEach(section.entries) { entry in
                            HistoryRow(entry: entry, viewModel: viewModel)
                                .overlay(alignment: .bottom) {
                                    if entry.id != section.entries.last?.id {
                                        Divider().padding(.leading, 96)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    EpisodeQueueSwipeAction(
                                        episodeID: entry.id,
                                        isQueued: queued.contains(entry.id)
                                    )
                                }
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listSectionSeparator(.hidden)
                }
            } else {
                emptyState
                    .plainListRow()
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("history.list")
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if viewModel.showsSearch {
                HistorySearchBar(viewModel: viewModel) { setSearching(false) }
                    // While closing, the bar stays in place so it rides down with the keyboard as it fades.
                    .opacity(isClosingSearch ? 0 : 1)
                    // Rising from the screen edge would hide the bar behind the keyboard until it caught up.
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 16)), removal: .identity))
            }
        }
        // Searching gives the screen to the results: the title bar steps aside and the filter tabs lead.
        .toolbarVisibility(hidesTitleBar ? .hidden : .automatic, for: .navigationBar)
        .navigationDestination(item: $viewModel.openedEpisode) { episodeID in
            EpisodeDetailView(episodeID: episodeID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .onAppear {
            if viewModel.showsSearch { setDockHidden(true) }
        }
        .onDisappear {
            setDockHidden(false)
        }
        .toolbar {
            // The button stays while searching: removing it in the same update that hides the title bar
            // makes the bar vanish at once instead of sliding away.
            if hasHistory {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        setSearching(true)
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("Search")
                    .accessibilityIdentifier("history.search")
                }
            }
        }
    }

    /// The search bar takes the dock's place above the keyboard, so both move in the same beat.
    private func setSearching(_ searching: Bool) {
        setDockHidden(searching)
        guard searching else {
            // A removed view stops following the keyboard, so the bar fades out while it rides the keyboard
            // down and leaves only once the keyboard has gone.
            withAnimation(HistorySearchBar.animation) {
                isClosingSearch = true
                viewModel.searchText = ""
                hidesTitleBar = false
            }
            Task { @MainActor in
                try? await Task.sleep(for: HistorySearchBar.keyboardDuration)
                guard isClosingSearch else { return }
                viewModel.endSearch()
                isClosingSearch = false
            }
            return
        }
        // Reopened mid-close: drop the fading bar so a fresh one appears and takes focus.
        if isClosingSearch {
            viewModel.endSearch()
            isClosingSearch = false
        }
        // Hiding the title bar in the same update that inserts the search bar makes it vanish in one frame,
        // so it slides away first and the search bar follows on the next pass.
        withAnimation(HistorySearchBar.animation) { hidesTitleBar = true }
        Task { @MainActor in
            withAnimation(HistorySearchBar.animation) { viewModel.showsSearch = true }
        }
    }

    private var filterPicker: some View {
        Picker("Show", selection: $viewModel.filter) {
            ForEach(HistoryViewModel.Filter.allCases) { filter in
                Text(filter.title).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .accessibilityIdentifier("history.filter")
    }

    private var emptyFilter: some View {
        switch viewModel.filter {
        case .inProgress:
            ContentUnavailableView(
                "Nothing in Progress",
                systemImage: "play.circle",
                description: Text("Episodes you’ve started and not finished appear here.")
            )
        case .all, .finished:
            ContentUnavailableView(
                "Nothing Finished Yet",
                systemImage: "checkmark.circle",
                description: Text("Episodes you finish appear here.")
            )
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No History Yet", systemImage: "headphones")
        } description: {
            Text("Episodes you play will appear here, newest first.")
        } actions: {
            Button("Browse Library") {
                dismiss()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("history.browseLibrary")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }
}

/// Search keeps its field just above the keyboard, which the system field doesn't guarantee: it moves
/// between the navigation bar and the keyboard from one presentation to the next.
private struct HistorySearchBar: View {
    /// The keyboard's own motion, about 0.25 s easing out, shared by the bar, the title bar and the list
    /// so the whole screen moves with the keyboard.
    static let keyboardDuration = Duration.milliseconds(250)
    static let animation = Animation.spring(duration: 0.25, bounce: 0)

    @Bindable var viewModel: HistoryViewModel
    let close: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search History", text: $viewModel.searchText)
                    .focused($isFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit { isFocused = false }
                    .accessibilityIdentifier("history.searchField")
                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
            .glassEffect(.regular, in: Capsule())

            Button {
                isFocused = false
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .frame(width: 48, height: 48)
            .glassEffect(.regular, in: Circle())
            .accessibilityLabel("Close Search")
            .accessibilityIdentifier("history.closeSearch")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        // Focusing on appear, not a frame later, raises the keyboard together with the bar.
        .onAppear { isFocused = true }
    }
}

/// One played episode. The current episode's row follows the playback clock, so it resolves its state in
/// its own body to keep ticks from rebuilding the list, its context menus and navigation destinations.
/// One played episode. One state reader drives the whole row, so the current episode's row follows the
/// playback clock without the list, its menus or its destinations rebuilding on each tick.
private struct HistoryRow: View {
    let entry: HistoryViewModel.Entry
    let viewModel: HistoryViewModel

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player

    private var episode: StoredEpisode { entry.episode }

    var body: some View {
        HistoryRowStateReader(episode: episode) { state, remaining in
            HStack(spacing: 0) {
                // A plain button opens the episode through the screen's one destination, so rows carry no link.
                Button {
                    viewModel.openedEpisode = episode.id
                } label: {
                    EpisodeRow(
                        title: episode.title,
                        subtitle: HistoryViewModel.detail(
                            podcastTitle: entry.podcastTitle, state: state, remaining: remaining
                        ),
                        artworkURL: episode.artworkURL ?? libraryStore.podcast(feedID: episode.id.feedID)?.artworkURL,
                        state: state,
                        showsAction: false
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history.episode.\(episode.id.feedID.rawValue):\(episode.id.guid)")

                Button {
                    viewModel.play(episode, player: player)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: state.actionSymbol)
                            .font(.system(size: 21, weight: .medium))
                        if let caption = state.actionCaption {
                            Text(caption).font(.system(size: 10))
                        }
                    }
                    .foregroundStyle(state.actionColor)
                    .frame(width: 52, height: 52)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("\(state.actionLabel) \(episode.title)")
                .accessibilityIdentifier("history.play.\(episode.id.feedID.rawValue):\(episode.id.guid)")
                .padding(.trailing, 8)
            }
        }
        .contextMenu {
            Button("Add to Queue", systemImage: "text.badge.plus") {
                player.addToQueue(episode.id)
            }
            EpisodeDownloadMenuItem(episodeID: episode.id)
        }
    }
}

/// History shows three states only: playing, in progress and finished. Queue and download states belong to
/// other screens.
private struct HistoryRowStateReader<Content: View>: View {
    @Environment(PlayerProxy.self) private var player
    let episode: StoredEpisode
    @ViewBuilder let content: (EpisodeRowState, TimeInterval?) -> Content

    var body: some View {
        let isCurrent = player.playback.identity?.episodeID == episode.id
        // Only the current row may read the clock: every row that reads it re-renders on each tick.
        let position = isCurrent && player.clock.identity?.episodeID == episode.id
            ? player.clock.position
            : episode.progress
        let duration = episode.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let fraction = EpisodeRowPresentation.rowFraction(duration.map { min(max(position / $0, 0), 1) } ?? 0)
        // Loading counts as playing, as in the mini player, and comes first as in the other rows: a finished
        // episode replaying offers Pause.
        let state: EpisodeRowState = if isCurrent, [.loading, .playing, .buffering].contains(player.playback.state) {
            .playing(progress: fraction)
        } else if episode.isPlayed
            || (isCurrent && ProgressRules.isComplete(position: position, duration: episode.duration)) {
            .played
        } else {
            .inProgress(progress: fraction)
        }
        // Whole minutes, as the row shows them, so a tick that changes nothing visible rebuilds nothing.
        content(state, duration.map { ceil(max(0, $0 - position) / 60) * 60 })
    }
}

#if DEBUG
#Preview("History") {
    PreviewHost { _ in
        NavigationStack {
            HistoryView()
        }
    }
}

#Preview("History - Empty") {
    PreviewHost(.empty) { _ in
        NavigationStack {
            HistoryView()
        }
    }
}
#endif
