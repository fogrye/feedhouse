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

    var body: some View {
        let listening = viewModel.continueListening(
            in: libraryStore, current: player.playback.identity?.episodeID
        )
        let releases = viewModel.newReleases(in: libraryStore)
        Group {
            if listening.isEmpty && releases.isEmpty {
                ContentUnavailableView(
                    "Nothing to Listen To",
                    systemImage: "headphones",
                    description: Text("Follow a podcast to see its episodes here.")
                )
            } else {
                // A List, so Continue Listening rows are cells whose context menu preview stays put while the
                // finger slides into the menu.
                List {
                        if !listening.isEmpty {
                            Text("Continue Listening")
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .label))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .padding(.bottom, 12)
                                .plainListRow()
                            ForEach(listening, id: \.id) { episode in
                                episodeLink(episode, identifier: "home.continue")
                                    .overlay(alignment: .bottom) {
                                        if episode.id != listening.last?.id {
                                            Divider().padding(.leading, 96)
                                        }
                                    }
                                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                        Button {
                                            viewModel.markPlayed(episode.id, actions: episodeActions)
                                        } label: {
                                            Label("Played", systemImage: "checkmark.circle")
                                        }
                                        .accessibilityLabel("Mark as Played")
                                        .accessibilityIdentifier("episode.swipe.markPlayed")
                                        .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
                                        .tint(.green)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        EpisodeQueueSwipeAction(
                                            episodeID: episode.id,
                                            isQueued: player.queue.contains { $0.episodeID == episode.id }
                                        )
                                    }
                                    .listRowInsets(EdgeInsets())
                                    .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                                    .listRowSeparator(.hidden)
                            }
                        }

                        if !releases.isEmpty {
                            Text("New Releases · \(releases.count)")
                                .font(.body)
                                .foregroundStyle(Color(uiColor: .label))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .padding(.bottom, 12)
                                .plainListRow()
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
                            .plainListRow()
                        }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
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
            EpisodeDownloadMenuItem(episodeID: episode.id)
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
            .contextMenu {
                Button("Mark as Played", systemImage: "checkmark.circle") {
                    viewModel.markPlayed(episode.id, actions: episodeActions)
                }
                .disabled(episodeActions.pendingPlayedMutations.contains(episode.id))
                Button("Add to Queue", systemImage: "text.badge.plus") {
                    player.addToQueue(episode.id)
                }
                EpisodeDownloadMenuItem(episodeID: episode.id)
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
            // A hidden link makes the whole row open the episode without List adding a disclosure chevron.
            .background {
                NavigationLink {
                    EpisodeDetailView(episodeID: episode.id, onPlaybackDockScroll: onPlaybackDockScroll)
                } label: {
                    EmptyView()
                }
                .opacity(0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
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
                .buttonStyle(.borderless)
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

