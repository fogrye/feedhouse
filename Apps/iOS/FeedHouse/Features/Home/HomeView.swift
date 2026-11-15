import FeedHouseCore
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
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(UpNextPlanner.self) private var planner
    @Environment(\.pushNavigationRoute) private var push
    @State private var viewModel = HomeViewModel()

    var body: some View {
        let listening = viewModel.continueListening(
            in: libraryStore, current: player.playback.identity?.episodeID
        )
        let releases = viewModel.newReleases(in: libraryStore)
        let groupCards = viewModel.groupCards(in: libraryStore, groups: groupLibrary, planner: planner)
        Group {
            if listening.isEmpty && releases.isEmpty && groupCards.isEmpty {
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
                            HStack {
                                Text("Continue Listening")
                                    .font(.headline)
                                    .foregroundStyle(Color(uiColor: .label))
                                    .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: 8)
                                Button("See All") {
                                    push(HistoryRoute(filter: .inProgress))
                                }
                                .font(.body)
                                .foregroundStyle(AppTheme.labelAccent)
                                .accessibilityIdentifier("home.continueListening.seeAll")
                            }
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

                        if !groupCards.isEmpty {
                            Text("Your Groups")
                                .font(.headline)
                                .foregroundStyle(Color(uiColor: .label))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                                .padding(.top, 24)
                                .padding(.bottom, 12)
                                .accessibilityAddTraits(.isHeader)
                                .plainListRow()
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 12) {
                                    ForEach(groupCards) { card in
                                        GroupCard(
                                            title: card.name,
                                            subtitle: card.subtitle,
                                            artworkURLs: card.artworkURLs,
                                            accessibilityIdentifier: "home.group.\(card.name)",
                                            actionAccessibilityIdentifier: "home.group.\(card.name).play",
                                            onSelect: { push(GroupRoute(id: card.id)) },
                                            onAction: { planner.playNow(card.id) }
                                        )
                                        .equatable()
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                            .scrollIndicators(.hidden)
                            .accessibilityIdentifier("home.groups")
                            .plainListRow()
                        }

                        if !releases.isEmpty {
                            Text("New Releases · \(releases.count)")
                                .font(.headline)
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
        .episodeRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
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
            push(viewModel.route(for: release))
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
                NavigationLink(value: AppShellViewModel.EpisodeRoute(episodeID: episode.id)) {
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
                    EpisodeRowActionLabel(state: presentation.state)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, 8)
                .accessibilityLabel("\(presentation.state.actionLabel) \(episode.title)")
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

