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

    @State private var searchText = ""
    @State private var presentingAddPodcast = false
    @State private var unfollowFailed = false

    private var podcasts: [StoredPodcast] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return libraryStore.snapshot.podcasts }

        return libraryStore.snapshot.podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        Group {
            if libraryStore.snapshot.podcasts.isEmpty {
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
            } else if podcasts.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                List(podcasts, id: \.feedID) { podcast in
                    NavigationLink(value: podcast.feedID) {
                        PodcastRow(
                            title: podcast.title,
                            subtitle: podcast.author,
                            artworkURL: podcast.artworkURL
                        )
                    }
                    .contextMenu {
                        let episode = latestEpisode(for: podcast)

                        Button {
                            if let episode {
                                player.playEpisode(episode.id)
                            }
                        } label: {
                            Label("Play Latest", systemImage: "play.fill")
                        }
                        .disabled(episode == nil)
                        .accessibilityIdentifier("library.podcast.playLatest")

                        Button {
                            if let episode {
                                player.playNext(episode.id)
                            }
                        } label: {
                            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                        }
                        .disabled(episode == nil)
                        .accessibilityIdentifier("library.podcast.playNext")

                        Divider()

                        Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
                            unfollow(podcast)
                        }
                        .tint(.red)
                        .accessibilityIdentifier("library.podcast.unfollow")
                    }
                    .overlay(alignment: .bottom) {
                        if podcast.feedID != podcasts.last?.feedID {
                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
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
            if !libraryStore.snapshot.podcasts.isEmpty {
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
        .sheet(isPresented: $presentingAddPodcast) {
            AddPodcastSheet()
        }
        .alert("Couldn’t Unfollow Podcast", isPresented: $unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .navigationDestination(for: FeedID.self) { feedID in
            PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

    private func latestEpisode(for podcast: StoredPodcast) -> StoredEpisode? {
        libraryStore.snapshot.episodes
            .filter { $0.id.feedID == podcast.feedID }
            .sorted {
                ($0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .first
    }

    private func unfollow(_ podcast: StoredPodcast) {
        do {
            try libraryStore.unfollow(feedID: podcast.feedID)
        } catch {
            unfollowFailed = true
        }
    }
}
