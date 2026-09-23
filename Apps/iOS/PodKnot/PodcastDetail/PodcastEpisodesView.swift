import PodKnotCore
import SwiftUI

struct PodcastEpisodesView: View {
    private enum SortOrder {
        case newest, oldest

        var title: String {
            switch self {
            case .newest: "Newest first"
            case .oldest: "Oldest first"
            }
        }
    }

    let podcast: StoredPodcast
    let episodes: [StoredEpisode]
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var searchText = ""
    @State private var sortOrder = SortOrder.newest
    @State private var hidesPlayed = false

    private var displayedEpisodes: [StoredEpisode] {
        let matchingEpisodes = episodes.filter { episode in
            searchText.isEmpty
                || episode.title.localizedCaseInsensitiveContains(searchText)
                || (episode.description?.localizedCaseInsensitiveContains(searchText) ?? false)
        }

        let unplayedEpisodes = hidesPlayed
            ? matchingEpisodes.filter {
                !ProgressRules.isComplete(position: $0.progress, duration: $0.duration)
            }
            : matchingEpisodes

        return Array(unplayedEpisodes.enumerated())
            .sorted { lhs, rhs in
                let lhsDate = lhs.element.publicationDate ?? .distantPast
                let rhsDate = rhs.element.publicationDate ?? .distantPast
                guard lhsDate != rhsDate else {
                    return sortOrder == .newest ? lhs.offset < rhs.offset : lhs.offset > rhs.offset
                }
                return sortOrder == .newest ? lhsDate > rhsDate : lhsDate < rhsDate
            }
            .map(\.element)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("\(podcast.title) · \(episodes.count) episodes")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search episodes", text: $searchText)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 16)

                HStack {
                    Menu {
                        Button("Newest first") {
                            sortOrder = .newest
                        }
                        Button("Oldest first") {
                            sortOrder = .oldest
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(sortOrder.title)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .menuIndicator(.hidden)
                    .accessibilityIdentifier("podcast.episodes.sort")
                    .accessibilityLabel(sortOrder.title)

                    Spacer(minLength: 0)

                    HStack(spacing: 7) {
                        Text("Hide played")
                        Toggle("", isOn: $hidesPlayed)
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
                        podcastArtworkURL: podcast.artworkURL,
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
    @Environment(DownloadService.self) private var downloads
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player

    let episodes: [StoredEpisode]
    let podcastArtworkURL: URL?
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var playedMutationFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                let isQueued = player.queue.contains { $0.episodeID == episode.id }

                let presentation = EpisodeRowPresentation(
                    episode: episode,
                    player: player,
                    downloads: downloads,
                    isQueued: isQueued
                )

                HStack(spacing: 0) {
                    NavigationLink {
                        EpisodeDetailView(
                            episodeID: episode.id,
                            onPlaybackDockScroll: onPlaybackDockScroll
                        )
                    } label: {
                        EpisodeRow(
                            title: episode.title,
                            subtitle: presentation.subtitle,
                            artworkURL: episode.artworkURL ?? podcastArtworkURL,
                            state: presentation.state,
                            showsAction: false
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(episode.title)

                    if isQueued && !isPlayed(episode) {
                        Menu {
                            episodeActions(for: episode, isQueued: true)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.headline)
                                .frame(width: 52, height: 52)
                        }
                        .accessibilityLabel("More actions for \(episode.title)")
                    } else {
                        Button {
                            primaryAction(for: episode)
                        } label: {
                            Image(systemName: primarySymbol(for: episode))
                                .font(.headline)
                                .frame(width: 52, height: 52)
                        }
                        .accessibilityLabel(
                            "\(isPlayed(episode) ? "Replay" : playLabel(for: episode)) \(episode.title)"
                        )
                        .accessibilityIdentifier("podcast.episode.primaryAction")
                    }
                }
                .contextMenu {
                    episodeActions(for: episode, isQueued: isQueued)
                }
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                if index < episodes.count - 1 {
                    Divider()
                        .padding(.leading, 96)
                }
            }
        }
        .alert("Couldn’t Update Episode", isPresented: $playedMutationFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    @ViewBuilder
    private func episodeActions(for episode: StoredEpisode, isQueued: Bool) -> some View {
        Button(playLabel(for: episode), systemImage: "play.fill") {
            primaryAction(for: episode)
        }

        if !isCurrent(episode) {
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

        if isPlayed(episode) {
            Button("Mark as Unplayed", systemImage: "arrow.counterclockwise") {
                setPlayed(episode.id, isPlayed: false)
            }
            .accessibilityIdentifier("episode.markUnplayed")
            .disabled(pendingPlayedMutations.contains(episode.id))
        } else {
            Button("Mark as Played", systemImage: "checkmark.circle") {
                setPlayed(episode.id, isPlayed: true)
            }
            .accessibilityIdentifier("episode.markPlayed")
            .disabled(pendingPlayedMutations.contains(episode.id))
        }

        NavigationLink {
            EpisodeDetailView(
                episodeID: episode.id,
                onPlaybackDockScroll: onPlaybackDockScroll
            )
        } label: {
            Label("Episode Info", systemImage: "info.circle")
        }

        if !isCurrent(episode), isQueued {
            Divider()

            Button("Remove from Queue", systemImage: "text.badge.minus", role: .destructive) {
                player.removeQueue(episode.id)
            }
            .tint(.red)
            .accessibilityIdentifier("episode.removeFromUpNext")
        }
    }

    private func primaryAction(for episode: StoredEpisode) {
        if isPlayed(episode) {
            player.playEpisode(episode.id)
            return
        }
        guard isCurrent(episode) else {
            player.playEpisode(episode.id)
            return
        }

        switch player.playback.state {
        case .playing:
            player.togglePlayPause()
        case .paused, .buffering:
            player.resumePlayback()
        case .idle, .loading, .failed:
            player.playEpisode(episode.id)
        }
    }

    private func primarySymbol(for episode: StoredEpisode) -> String {
        if isCurrent(episode), player.playback.state == .playing {
            return "pause.fill"
        }
        return isPlayed(episode) ? "arrow.counterclockwise" : "play.fill"
    }

    private func playLabel(for episode: StoredEpisode) -> String {
        if isPlayed(episode) {
            "Play Again"
        } else if episode.progress > 0
            || (player.clock.identity?.episodeID == episode.id && player.clock.position > 0) {
            "Resume"
        } else {
            "Play"
        }
    }

    private func isCurrent(_ episode: StoredEpisode) -> Bool {
        player.playback.identity?.episodeID == episode.id
    }
    private func isPlayed(_ episode: StoredEpisode) -> Bool {
        let position = player.clock.identity?.episodeID == episode.id
            ? player.clock.position
            : episode.progress
        return ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
            || ProgressRules.isComplete(position: position, duration: episode.duration)
    }

    private func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: isPlayed)
                if isPlayed {
                    player.removeQueue(episodeID)
                }
            } catch {
                playedMutationFailed = true
            }
        }
    }
}
