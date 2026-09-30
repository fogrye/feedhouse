import PodKnotCore
import SwiftUI
import UIKit

struct HomeView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(EpisodeActions.self) private var episodeActions
    @State private var viewModel = HomeViewModel()
    @State private var rowWidth: CGFloat = 0
    @Environment(DownloadService.self) private var downloads
    @Environment(ArtworkStore.self) private var artworkStore

    var body: some View {
        let listening = viewModel.continueListening(in: libraryStore)
        let releases = viewModel.newReleases(in: libraryStore)
        Group {
            if listening.isEmpty && releases.isEmpty {
                ContentUnavailableView(
                    "Nothing to Listen To",
                    systemImage: "headphones",
                    description: Text("Follow a podcast to see its episodes here.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !listening.isEmpty {
                            Text("Continue Listening")
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .label))
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .padding(.bottom, 12)
                            VStack(spacing: 0) {
                                ForEach(listening, id: \.id) { episode in
                                    episodeLink(episode, identifier: "home.continue")
                                    if episode.id != listening.last?.id {
                                        Divider().padding(.leading, 96)
                                    }
                                }
                            }
                            .background(Color(uiColor: .secondarySystemGroupedBackground))
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
                        }

                        if !releases.isEmpty {
                            Text("New Releases · \(releases.count)")
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .label))
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .padding(.bottom, 12)
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 12) {
                                    ForEach(releases) { release in
                                        releaseCard(release)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                            .scrollIndicators(.hidden)
                            .accessibilityIdentifier("home.releases")
                        }
                    }
                }
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(item: $viewModel.selectedRelease) { route in
            switch route {
            case .episode(let id):
                EpisodeDetailView(episodeID: id, onPlaybackDockScroll: onPlaybackDockScroll)
            case .podcast(let id):
                PodcastDetailView(
                    feedID: id,
                    scrollToLatestEpisodes: true,
                    onPlaybackDockScroll: onPlaybackDockScroll
                )
            }
        }
        .alert("Couldn’t Mark Episode as Played", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func releaseCard(_ release: HomeViewModel.Release) -> some View {
        let podcast = release.podcast
        let episode = release.episode
        let count = release.count
        return Button {
            viewModel.select(release)
        } label: {
            releaseCardContent(podcast: podcast, episode: episode, count: count)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(
                    "\(podcast.title), \(PodcastRow.cappedCount(count)) "
                        + "\(count == 1 ? "episode" : "episodes"), \(episode.title)"
                )
                .accessibilityIdentifier("home.new.\(episode.id.feedID.rawValue):\(episode.id.guid)")
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contextMenu {
            Button("Add to Queue", systemImage: "text.badge.plus") {
                player.addToQueue(episode.id)
            }
            Button("Mark as Played", systemImage: "checkmark.circle") {
                viewModel.markPlayed(episode.id, actions: episodeActions)
            }
            .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
        }
        .accessibilityActions {
            Button("Add to Queue") {
                player.addToQueue(episode.id)
            }
            Button("Mark as Played") {
                viewModel.markPlayed(episode.id, actions: episodeActions)
            }
            .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
        }
    }

    private func releaseCardContent(podcast: StoredPodcast, episode: StoredEpisode, count: Int) -> some View {
        HStack(spacing: 10) {
            ArtworkView(
                url: episode.artworkURL ?? podcast.artworkURL,
                size: 48,
                accessibilityLabel: "Artwork for \(podcast.title)"
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.title)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(PodcastRow.cappedCount(count)) \(count == 1 ? "episode" : "episodes")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(width: 166, height: 74, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private func episodeLink(_ episode: StoredEpisode, identifier: String) -> some View {
        episodeRow(episode, identifier: identifier)
            .background(Color(uiColor: .secondarySystemGroupedBackground))
            .contextMenu {
                Button("Mark as Played", systemImage: "checkmark.circle") {
                    viewModel.markPlayed(episode.id, actions: episodeActions)
                }
                .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    player.addToQueue(episode.id)
                }
            } preview: {
                episodeRow(episode, identifier: identifier)
                    .episodeRowMenuPreview(
                        width: rowWidth, player: player, downloads: downloads, artworkStore: artworkStore
                    )
            }
            .accessibilityActions {
                Button("Mark as Played") {
                    viewModel.markPlayed(episode.id, actions: episodeActions)
                }
                .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
                Button("Add to Queue") {
                    player.addToQueue(episode.id)
                }
            }
    }

    private func episodeRow(_ episode: StoredEpisode, identifier: String) -> some View {
        let isQueued = player.queue.contains { $0.episodeID == episode.id }

        return HStack(spacing: 0) {
            NavigationLink {
                EpisodeDetailView(episodeID: episode.id, onPlaybackDockScroll: onPlaybackDockScroll)
            } label: {
                EpisodeRowPresentationReader(episode: episode, isQueued: isQueued) { presentation in
                    EpisodeRow(
                        title: episode.title,
                        subtitle: presentation.subtitle,
                        artworkURL: episode.artworkURL ?? libraryStore.podcast(feedID: episode.id.feedID)?.artworkURL,
                        state: presentation.state,
                        showsAction: false
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("\(identifier).\(episode.id.feedID.rawValue):\(episode.id.guid)")

            EpisodeRowPresentationReader(episode: episode, isQueued: isQueued) { presentation in
                Button {
                    viewModel.play(episode.id, player: player)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: presentation.state.actionSymbol)
                            .font(.system(size: 21, weight: .medium))
                        if let caption = presentation.state.actionCaption {
                            Text(caption).font(.system(size: 10))
                        }
                    }
                    .foregroundStyle(presentation.state.actionColor)
                    .frame(width: 52, height: 52)
                }
                .accessibilityLabel(
                    "\(presentation.state == .queued ? "Play Now" : presentation.state.actionLabel) \(episode.title)"
                )
            }
        }
    }

}

#if DEBUG
#Preview("Home") {
    PreviewHost { _ in
        NavigationStack {
            HomeView()
        }
    }
}

#Preview("Home - Empty") {
    PreviewHost(.empty) { _ in
        NavigationStack {
            HomeView()
        }
    }
}
#endif

