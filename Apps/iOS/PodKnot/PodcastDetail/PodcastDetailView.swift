import PodKnotCore
import SwiftUI

struct PodcastDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore

    let feedID: FeedID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        feedID: FeedID,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.feedID = feedID
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @State private var unfollowFailed = false
    @State private var isCollapsedTitleVisible = false

    private var podcast: StoredPodcast? {
        libraryStore.podcast(feedID: feedID)
    }

    private var episodes: [StoredEpisode] {
        libraryStore.snapshot.episodes.filter { $0.id.feedID == feedID }
    }

    var body: some View {
        Group {
            if let podcast {
                let podcastEpisodes = episodes
                let hasEpisodeArchive = podcastEpisodes.count > 5
                let displayedEpisodes = hasEpisodeArchive
                    ? Array(podcastEpisodes.prefix(5))
                    : podcastEpisodes

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        podcastHeader(podcast, episodes: podcastEpisodes)

                        Text(hasEpisodeArchive ? "Latest episodes" : "Episodes")
                            .font(.body)
                            .padding(.horizontal, 20)
                            .padding(.top, 6)
                            .padding(.bottom, 24)

                        if podcastEpisodes.isEmpty {
                            ContentUnavailableView(
                                "No Episodes",
                                systemImage: "rectangle.stack",
                                description: Text("This podcast has no episodes yet.")
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        } else {
                            PodcastEpisodeRows(
                                episodes: displayedEpisodes,
                                podcastArtworkURL: podcast.artworkURL,
                                onPlaybackDockScroll: onPlaybackDockScroll
                            )

                            if hasEpisodeArchive {
                                NavigationLink {
                                    PodcastEpisodesView(
                                        podcast: podcast,
                                        episodes: podcastEpisodes,
                                        onPlaybackDockScroll: onPlaybackDockScroll
                                    )
                                } label: {
                                    HStack {
                                        Text("See all \(podcastEpisodes.count) episodes")
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 16)
                                    .frame(width: 370, height: 48)
                                    .background(
                                        Color(uiColor: .secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("podcast.detail.seeAllEpisodes")
                                .frame(maxWidth: .infinity)
                                .padding(.top, 16)
                                .padding(.bottom, 90)
                            }
                        }
                    }
                }
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(podcast.title)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .opacity(isCollapsedTitleVisible ? 1 : 0)
                            .offset(y: isCollapsedTitleVisible ? 0 : 6)
                            .accessibilityHidden(!isCollapsedTitleVisible)
                            .accessibilityIdentifier(
                                isCollapsedTitleVisible
                                    ? "podcast.detail.collapsedTitle"
                                    : "podcast.detail.collapsedTitle.hidden"
                            )
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Unfollow", role: .destructive, action: unfollow)
                                .accessibilityIdentifier("podcast.unfollow")
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("podcast.more")
                    }
                }
            } else {
                ContentUnavailableView(
                    "Podcast Unavailable",
                    systemImage: "books.vertical",
                    description: Text("This podcast is no longer in your library.")
                )
                .navigationTitle("Podcast")
            }
        }
        .alert("Couldn’t Unfollow Podcast", isPresented: $unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this podcast.")
        }
    }

    @ViewBuilder
    private func podcastHeader(_ podcast: StoredPodcast, episodes: [StoredEpisode]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            podcastArtwork(podcast)
                .frame(maxWidth: .infinity)
            podcastDetails(podcast, episodeSummary: episodeSummary(for: episodes))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
    }

    private func podcastArtwork(_ podcast: StoredPodcast) -> some View {
        ArtworkView(
            url: podcast.artworkURL,
            size: 160,
            accessibilityLabel: "Artwork for \(podcast.title)"
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(podcast.artworkURL == nil ? "Artwork unavailable" : "Artwork for \(podcast.title)")
        .accessibilityValue(podcast.artworkURL == nil ? "Unavailable" : "Available")
        .accessibilityIdentifier("podcast.detail.artwork")
    }

    private func podcastDetails(_ podcast: StoredPodcast, episodeSummary: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let author = podcast.author, !author.isEmpty {
                Text(author)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            Text(podcast.title)
                .font(.title.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("podcast.detail.title")
                .onScrollVisibilityChange(threshold: 0.01) { isVisible in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isCollapsedTitleVisible = !isVisible
                    }
                }
            Text(episodeSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Label("Following", systemImage: "checkmark")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                .accessibilityLabel("Following")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func episodeSummary(for episodes: [StoredEpisode]) -> String {
        let played = episodes.reduce(into: 0) { count, episode in
            if ProgressRules.isComplete(position: episode.progress, duration: episode.duration) {
                count += 1
            }
        }
        let episodeLabel = episodes.count == 1 ? "episode" : "episodes"
        return "\(episodes.count) \(episodeLabel) · \(played) played"
    }

    private func unfollow() {
        do {
            try libraryStore.unfollow(feedID: feedID)
            dismiss()
        } catch {
            unfollowFailed = true
        }
    }

}

private struct PodcastEpisodesView: View {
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

private struct PodcastEpisodeRows: View {
    @Environment(DownloadService.self) private var downloads
    @Environment(PlayerProxy.self) private var player

    let episodes: [StoredEpisode]
    let podcastArtworkURL: URL?
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                let presentation = EpisodeRowPresentation(
                    episode: episode,
                    player: player,
                    downloads: downloads,
                    isQueued: player.queue.contains { $0.episodeID == episode.id }
                )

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
                        state: presentation.state
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(episode.title)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                if index < episodes.count - 1 {
                    Divider()
                        .padding(.leading, 96)
                }
            }
        }
    }
}
