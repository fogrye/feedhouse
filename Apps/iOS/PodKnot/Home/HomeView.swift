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
    @State private var markingPlayedFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []
    @State private var selectedRelease: ReleaseRoute?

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
                ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .prefix(3)
            .map { $0 }
    }

    private struct ReleaseRoute: Hashable, Identifiable {
        let id: EpisodeID
    }

    private struct Release: Identifiable {
        let podcast: StoredPodcast
        let episode: StoredEpisode
        var id: EpisodeID { episode.id }
    }

    private var newReleases: [Release] {
        let podcastsByFeed = Dictionary(
            uniqueKeysWithValues: libraryStore.snapshot.podcasts.map { ($0.feedID, $0) }
        )
        let episodes = followedEpisodes
            .filter { $0.progress <= 0 && $0.id != libraryStore.snapshot.current }
            .sorted {
                ($0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.publicationDate ?? .distantPast, $1.id.guid)
            }
        var seenFeeds: Set<FeedID> = []
        return episodes.compactMap { episode in
            guard seenFeeds.insert(episode.id.feedID).inserted,
                  let podcast = podcastsByFeed[episode.id.feedID] else { return nil }
            return Release(podcast: podcast, episode: episode)
        }
    }

    var body: some View {
        let listening = continueListening
        let releases = newReleases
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
                                        releaseCard(podcast: release.podcast, episode: release.episode)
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
        .navigationDestination(item: $selectedRelease) { route in
            EpisodeDetailView(episodeID: route.id, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .alert("Couldn’t Mark Episode as Played", isPresented: $markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func releaseCard(podcast: StoredPodcast, episode: StoredEpisode) -> some View {
        Button {
            selectedRelease = ReleaseRoute(id: episode.id)
        } label: {
            releaseCardContent(podcast: podcast, episode: episode)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(podcast.title), \(episode.title)")
                .accessibilityIdentifier("home.new.\(episode.id.feedID.rawValue):\(episode.id.guid)")
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18))
        .contextMenu {
            Button("Add to Queue", systemImage: "text.badge.plus") {
                player.addToQueue(episode.id)
            }
            Button("Mark as Played", systemImage: "checkmark.circle") {
                markPlayed(episode.id)
            }
            .disabled(pendingPlayedMutations.contains(episode.id))
        }
        .accessibilityActions {
            Button("Add to Queue") {
                player.addToQueue(episode.id)
            }
            Button("Mark as Played") {
                markPlayed(episode.id)
            }
            .disabled(pendingPlayedMutations.contains(episode.id))
        }
    }

    private func releaseCardContent(podcast: StoredPodcast, episode: StoredEpisode) -> some View {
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
                Text("New episode")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .frame(width: 166, height: 74, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func episodeLink(_ episode: StoredEpisode, identifier: String) -> some View {
        let presentation = EpisodeRowPresentation(
            episode: episode,
            player: player,
            downloads: downloads,
            isQueued: player.queue.contains { $0.episodeID == episode.id }
        )

        return HStack(spacing: 0) {
            NavigationLink {
                EpisodeDetailView(episodeID: episode.id, onPlaybackDockScroll: onPlaybackDockScroll)
            } label: {
                EpisodeRow(
                    title: episode.title,
                    subtitle: presentation.subtitle,
                    artworkURL: episode.artworkURL ?? libraryStore.podcast(feedID: episode.id.feedID)?.artworkURL,
                    state: presentation.state,
                    showsAction: false
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("\(identifier).\(episode.id.feedID.rawValue):\(episode.id.guid)")

            Button {
                if player.playback.identity?.episodeID == episode.id {
                    switch player.playback.state {
                    case .playing: player.togglePlayPause()
                    case .paused, .buffering: player.resumePlayback()
                    default: player.playEpisode(episode.id)
                    }
                } else {
                    player.playEpisode(episode.id)
                }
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
        .contextMenu {
            Button("Mark as Played", systemImage: "checkmark.circle") {
                markPlayed(episode.id)
            }
            .disabled(pendingPlayedMutations.contains(episode.id))
            Button("Add to Queue", systemImage: "text.badge.plus") {
                player.addToQueue(episode.id)
            }
        }
        .accessibilityActions {
            Button("Mark as Played") {
                markPlayed(episode.id)
            }
            .disabled(pendingPlayedMutations.contains(episode.id))
            Button("Add to Queue") {
                player.addToQueue(episode.id)
            }
        }
    }

    private func markPlayed(_ episodeID: EpisodeID) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: true)
                player.removeQueue(episodeID)
            } catch {
                markingPlayedFailed = true
            }
        }
    }
}

