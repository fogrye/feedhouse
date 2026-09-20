import PodKnotCore
import SwiftUI
import UIKit

struct HomeView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player

    private var followedEpisodes: [StoredEpisode] {
        let followedFeedIDs = Set(libraryStore.snapshot.podcasts.map(\.feedID))
        return libraryStore.snapshot.episodes.filter { followedFeedIDs.contains($0.id.feedID) }
    }

    private var continueListening: [StoredEpisode] {
        followedEpisodes
            .filter {
                ($0.id == libraryStore.snapshot.current || $0.progress > 0)
                    && !ProgressRules.isComplete(position: $0.progress, duration: $0.duration)
            }
            .sorted {
                ($0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.publicationDate ?? .distantPast, $1.id.guid)
            }
    }

    private var newEpisodes: [StoredEpisode] {
        followedEpisodes
            .filter { $0.progress <= 0 && $0.id != libraryStore.snapshot.current }
            .sorted {
                ($0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.publicationDate ?? .distantPast, $1.id.guid)
            }
    }

    var body: some View {
        Group {
            if continueListening.isEmpty && newEpisodes.isEmpty {
                ContentUnavailableView(
                    "Nothing to Listen To",
                    systemImage: "headphones",
                    description: Text("Follow a podcast to see its episodes here.")
                )
            } else {
                List {
                    if !continueListening.isEmpty {
                        Section("Continue Listening") {
                            ForEach(continueListening, id: \.id) { episode in
                                episodeLink(episode, identifier: "home.continue")
                            }
                        }
                    }

                    if !newEpisodes.isEmpty {
                        Section("New Episodes") {
                            ForEach(newEpisodes, id: \.id) { episode in
                                episodeLink(episode, identifier: "home.new")
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: EpisodeID.self) { episodeID in
            EpisodeDetailView(episodeID: episodeID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

    private func episodeLink(_ episode: StoredEpisode, identifier: String) -> some View {
        let presentation = EpisodeRowPresentation(
            episode: episode,
            player: player,
            downloads: downloads,
            isQueued: player.queue.contains { $0.episodeID == episode.id }
        )

        return NavigationLink(value: episode.id) {
            EpisodeRow(
                title: episode.title,
                subtitle: presentation.subtitle,
                artworkURL: episode.artworkURL,
                state: presentation.state
            )
        }
        .listRowInsets(.init())
        .accessibilityIdentifier("\(identifier).\(episode.id.feedID.rawValue):\(episode.id.guid)")
    }
}
