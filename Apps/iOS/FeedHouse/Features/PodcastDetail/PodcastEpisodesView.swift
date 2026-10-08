import FeedHouseCore
import SwiftUI

struct PodcastEpisodesView: View {

    @Environment(LibraryStore.self) private var libraryStore
    let feedID: FeedID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var viewModel = PodcastEpisodesViewModel()

    var body: some View {
        let podcast = libraryStore.podcast(feedID: feedID)
        let episodes = viewModel.episodes(for: feedID, library: libraryStore)
        let displayedEpisodes = viewModel.displayedEpisodes(episodes)
        List {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(podcast?.title ?? "Podcast") · \(episodes.count) episodes")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search episodes", text: $viewModel.searchText)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule(style: .continuous)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 16)

                HStack {
                    Menu {
                        Button("Newest first") {
                            viewModel.sortOrder = .newest
                        }
                        Button("Oldest first") {
                            viewModel.sortOrder = .oldest
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(viewModel.sortOrder.title)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .menuIndicator(.hidden)
                    .accessibilityIdentifier("podcast.episodes.sort")
                    .accessibilityLabel(viewModel.sortOrder.title)

                    Spacer(minLength: 0)

                    HStack(spacing: 7) {
                        Text("Hide played")
                        Toggle("", isOn: $viewModel.hidesPlayed)
                            .labelsHidden()
                            .accessibilityIdentifier("podcast.episodes.hidePlayed")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .plainListRow()

            if displayedEpisodes.isEmpty {
                ContentUnavailableView(
                    "No Episodes",
                    systemImage: "rectangle.stack",
                    description: Text("No episodes match the current filters.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .plainListRow()
            } else {
                PodcastEpisodeRows(
                    episodes: displayedEpisodes,
                    podcastArtworkURL: podcast?.artworkURL,
                    onPlaybackDockScroll: onPlaybackDockScroll
                )
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Episodes")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: viewModel.searchText) {
            await viewModel.searchNotes(in: feedID, library: libraryStore)
        }
    }
}

extension View {
    /// Non-episode content in a page built as a `List`: edge to edge, on the page background, no separator.
    func plainListRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct PodcastEpisodeRows: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(EpisodeActions.self) private var episodeActions

    let episodes: [StoredEpisode]
    let podcastArtworkURL: URL?
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var viewModel = PodcastEpisodeRowsViewModel()

    /// Emits `List` rows: a List cell is what gives the context menu a preview that stays put while the
    /// finger slides into the menu and leaves the row untouched once it closes.
    var body: some View {
        ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
            let isQueued = player.queue.contains { $0.episodeID == episode.id }

            episodeRow(episode, isQueued: isQueued)
                .overlay(alignment: .bottom) {
                    if index < episodes.count - 1 {
                        Divider()
                            .padding(.leading, 96)
                    }
                }
                .contextMenu {
                    episodeActions(for: episode, isQueued: isQueued)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        viewModel.setPlayed(episode.id, isPlayed: !episode.isPlayed, actions: episodeActions)
                    } label: {
                        Label(episode.isPlayed ? "Unplayed" : "Played",
                              systemImage: episode.isPlayed ? "arrow.counterclockwise" : "checkmark.circle")
                    }
                    .accessibilityLabel(episode.isPlayed ? "Mark as Unplayed" : "Mark as Played")
                    .accessibilityIdentifier(episode.isPlayed ? "episode.swipe.markUnplayed" : "episode.swipe.markPlayed")
                    .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
                    .tint(episode.isPlayed ? .orange : .green)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    EpisodeQueueSwipeAction(episodeID: episode.id, isQueued: isQueued)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                .listRowSeparator(.hidden)
        }
        .alert("Couldn’t Update Episode", isPresented: $viewModel.playedMutationFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func episodeRow(_ episode: StoredEpisode, isQueued: Bool) -> some View {
        HStack(spacing: 0) {
            EpisodeRowPresentationReader(episode: episode, isQueued: isQueued) { presentation in
                EpisodeRow(
                    title: episode.title,
                    subtitle: presentation.subtitle,
                    artworkURL: episode.artworkURL ?? podcastArtworkURL,
                    state: presentation.state,
                    showsAction: false
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // A hidden link makes the whole row open the episode without List adding a disclosure chevron.
            .background {
                NavigationLink {
                    EpisodeDetailView(
                        episodeID: episode.id,
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                } label: {
                    EmptyView()
                }
                .opacity(0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(episode.title)
            .accessibilityAddTraits(.isButton)

            EpisodeRowPresentationReader(episode: episode, isQueued: isQueued) { presentation in
                Button {
                    viewModel.primaryAction(for: episode, player: player)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: presentation.state.actionSymbol)
                            .font(.system(size: 21, weight: .medium))
                        if let caption = presentation.state.actionCaption {
                            Text(caption).font(.system(size: 10))
                        }
                    }
                    .frame(width: 52, height: 52)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(
                    "\(viewModel.primaryLabel(for: episode, state: presentation.state, player: player)) \(episode.title)"
                )
                .accessibilityIdentifier("podcast.episode.primaryAction")
            }
        }
    }

    @ViewBuilder
    private func episodeActions(for episode: StoredEpisode, isQueued: Bool) -> some View {
        let playLabel = viewModel.playLabel(for: episode, player: player)
        Button(playLabel, systemImage: playLabel == "Pause" ? "pause.fill" : "play.fill") {
            viewModel.primaryAction(for: episode, player: player)
        }

        if !viewModel.isCurrent(episode, player: player) {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                player.playNext(episode.id)
            }
            .accessibilityIdentifier("episode.playNext")

            if !isQueued {
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    player.addToQueue(episode.id)
                }
                .accessibilityIdentifier("episode.addToUpNext")
            }
        }

        if episode.isPlayed {
            Button("Mark as Unplayed", systemImage: "arrow.counterclockwise") {
                viewModel.setPlayed(episode.id, isPlayed: false, actions: episodeActions)
            }
            .accessibilityIdentifier("episode.markUnplayed")
            .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
        } else {
            Button("Mark as Played", systemImage: "checkmark.circle") {
                viewModel.setPlayed(episode.id, isPlayed: true, actions: episodeActions)
            }
            .accessibilityIdentifier("episode.markPlayed")
            .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
        }

        EpisodeDownloadMenuItem(episodeID: episode.id)

        NavigationLink {
            EpisodeDetailView(
                episodeID: episode.id,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        } label: {
            Label("Episode Info", systemImage: "info.circle")
        }

        if !viewModel.isCurrent(episode, player: player), isQueued {
            Divider()

            Button("Remove from Queue", systemImage: "text.badge.minus", role: .destructive) {
                player.removeQueue(episode.id)
            }
            .tint(.red)
            .accessibilityIdentifier("episode.removeFromUpNext")
        }
    }

}

#if DEBUG
#Preview("Podcast Episodes") {
    PreviewHost { context in
        NavigationStack {
            PodcastEpisodesView(feedID: context.podcast.feedID, onPlaybackDockScroll: { _ in })
        }
    }
}

#Preview("Episode Rows") {
    PreviewHost { context in
        NavigationStack {
            List {
                PodcastEpisodeRows(
                    episodes: [context.episode],
                    podcastArtworkURL: context.podcast.artworkURL,
                    onPlaybackDockScroll: { _ in }
                )
            }
            .listStyle(.plain)
        }
    }
}
#endif
