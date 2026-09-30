import PodKnotCore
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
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

                if displayedEpisodes.isEmpty {
                    ContentUnavailableView(
                        "No Episodes",
                        systemImage: "rectangle.stack",
                        description: Text("No episodes match the current filters.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else {
                    PodcastEpisodeRows(
                        episodes: displayedEpisodes,
                        podcastArtworkURL: podcast?.artworkURL,
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                }
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Episodes")
        .navigationBarTitleDisplayMode(.inline)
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
    @State private var rowWidth: CGFloat = 0
    @Environment(DownloadService.self) private var downloads
    @Environment(ArtworkStore.self) private var artworkStore

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                let isQueued = player.queue.contains { $0.episodeID == episode.id }

                episodeRow(episode, isQueued: isQueued)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .contextMenu {
                        episodeActions(for: episode, isQueued: isQueued)
                    } preview: {
                        episodeRow(episode, isQueued: isQueued)
                            .episodeRowMenuPreview(
                        width: rowWidth, player: player, downloads: downloads, artworkStore: artworkStore
                    )
                    }

                if index < episodes.count - 1 {
                    Divider()
                        .padding(.leading, 96)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .alert("Couldn’t Update Episode", isPresented: $viewModel.playedMutationFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func episodeRow(_ episode: StoredEpisode, isQueued: Bool) -> some View {
        HStack(spacing: 0) {
            NavigationLink {
                EpisodeDetailView(
                    episodeID: episode.id,
                    onPlaybackDockScroll: onPlaybackDockScroll
                )
            } label: {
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
            }
            .buttonStyle(.plain)
            .accessibilityLabel(episode.title)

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
            ScrollView {
                PodcastEpisodeRows(
                    episodes: [context.episode],
                    podcastArtworkURL: context.podcast.artworkURL,
                    onPlaybackDockScroll: { _ in }
                )
            }
        }
    }
}
#endif
