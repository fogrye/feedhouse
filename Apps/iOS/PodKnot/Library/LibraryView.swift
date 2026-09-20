import PodKnotCore
import SwiftUI
import UIKit

struct LibraryView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore

    @State private var searchText = ""
    @State private var presentingAddPodcast = false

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
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
                }
                .listStyle(.plain)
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
        .navigationDestination(for: FeedID.self) { feedID in
            PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }
}
