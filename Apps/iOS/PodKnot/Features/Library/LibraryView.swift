import PodKnotCore
import SwiftUI
import UIKit

struct LibraryView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory
    @Environment(DiscoveryClients.self) private var discoveryClients

    @State private var viewModel = LibraryViewModel()

    var body: some View {
        let visiblePodcasts = viewModel.podcasts(in: libraryStore)
        Group {
            if libraryStore.libraryList.podcasts.isEmpty {
                ContentUnavailableView {
                    Label("No Podcasts", systemImage: "books.vertical")
                } description: {
                    Text("Add a podcast to start your library.")
                } actions: {
                    Button("Add Podcast") {
                        viewModel.presentingAddPodcast = true
                    }
                    .accessibilityIdentifier("library.addPodcast")
                }
            } else if visiblePodcasts.isEmpty {
                ContentUnavailableView.search(text: viewModel.searchText)
            } else {
                List(visiblePodcasts, id: \.feedID) { podcast in
                    NavigationLink(value: podcast.feedID) {
                        PodcastRow(
                            title: podcast.title,
                            subtitle: podcast.author,
                            artworkURL: podcast.artworkURL,
                            newEpisodeCount: libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID] ?? 0
                        )
                    }
                    .task(id: podcast.author) {
                        if let author = podcast.author {
                            studioDirectory.load(author: author)
                        }
                    }
                    .contextMenu {
                        PodcastActionMenu(
                            episodes: libraryStore.snapshot.episodes.filter { $0.id.feedID == podcast.feedID },
                            current: player.playback.identity?.episodeID ?? libraryStore.snapshot.current,
                            player: player,
                            isUnfollowing: viewModel.pendingUnfollows.contains(podcast.feedID),
                            identifierPrefix: "library.podcast",
                            studioName: viewModel.studioName(
                                for: podcast, directory: studioDirectory, libraryStore: libraryStore
                            ),
                            openStudio: { viewModel.openStudio(for: podcast) },
                            unfollow: { viewModel.unfollow(podcast, libraryStore: libraryStore) }
                        )
                    }
                    .overlay(alignment: .bottom) {
                        if podcast.feedID != visiblePodcasts.last?.feedID {
                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityValue(
                        libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID]
                            .map { PodcastRow.badgeLabel(for: $0) } ?? ""
                    )
                }
                .listStyle(.plain)
                .listSectionSeparator(.hidden, edges: .top)
                .scrollContentBackground(.hidden)
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Library")
        .toolbarTitleDisplayMode(.large)
        .searchable(
            text: $viewModel.searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search Library"
        )
        .toolbar {
            if !libraryStore.libraryList.podcasts.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        viewModel.presentingAddPodcast = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Podcast")
                    .accessibilityIdentifier("library.addPodcast")
                }
            }
        }
        .navigationDestination(isPresented: $viewModel.presentingAddPodcast) {
            AddPodcastView(clients: discoveryClients, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .alert("Couldn’t Unfollow Podcast", isPresented: $viewModel.unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .navigationDestination(for: FeedID.self) { feedID in
            PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(item: $viewModel.selectedStudio) { studio in
            StudioView(name: studio.name, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

}

#if DEBUG
#Preview("Library") {
    PreviewHost { _ in
        NavigationStack {
            LibraryView()
        }
    }
}

#Preview("Library - Empty") {
    PreviewHost(.empty) { _ in
        NavigationStack {
            LibraryView()
        }
    }
}
#endif
