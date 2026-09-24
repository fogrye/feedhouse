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

    @State private var searchText = ""
    @State private var presentingAddPodcast = false
    @State private var unfollowFailed = false
    @State private var pendingUnfollows: Set<FeedID> = []
    @State private var selectedStudio: StudioRoute?
    private var podcasts: [StoredPodcast] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return libraryStore.libraryList.podcasts }
        return libraryStore.libraryList.podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        let visiblePodcasts = podcasts
        Group {
            if libraryStore.libraryList.podcasts.isEmpty {
                ContentUnavailableView {
                    Label("No Podcasts", systemImage: "books.vertical")
                } description: {
                    Text("Add a podcast to start your library.")
                } actions: {
                    Button("Add Podcast") {
                        presentingAddPodcast = true
                    }
                    .accessibilityIdentifier("library.addPodcast")
                }
            } else if visiblePodcasts.isEmpty {
                ContentUnavailableView.search(text: searchText)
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
                            isUnfollowing: pendingUnfollows.contains(podcast.feedID),
                            identifierPrefix: "library.podcast",
                            studioName: studioName(for: podcast),
                            openStudio: {
                                if let author = podcast.author {
                                    selectedStudio = StudioRoute(name: author)
                                }
                            },
                            unfollow: { unfollow(podcast) }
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
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search Library"
        )
        .toolbar {
            if !libraryStore.libraryList.podcasts.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        presentingAddPodcast = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Podcast")
                    .accessibilityIdentifier("library.addPodcast")
                }
            }
        }
        .navigationDestination(isPresented: $presentingAddPodcast) {
            AddPodcastView(onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .alert("Couldn’t Unfollow Podcast", isPresented: $unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .navigationDestination(for: FeedID.self) { feedID in
            PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .navigationDestination(item: $selectedStudio) { studio in
            StudioView(name: studio.name, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

    private func studioName(for podcast: StoredPodcast) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return studioDirectory.podcasts(for: author, library: libraryStore.snapshot.podcasts).count > 1
            ? author : nil
    }

    private func unfollow(_ podcast: StoredPodcast) {
        guard pendingUnfollows.insert(podcast.feedID).inserted else { return }
        Task { @MainActor in
            defer { pendingUnfollows.remove(podcast.feedID) }
            do {
                try await libraryStore.unfollow(feedID: podcast.feedID)
            } catch {
                unfollowFailed = true
            }
        }
    }
}
