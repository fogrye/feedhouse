import PodKnotCore
import SwiftUI

struct PodcastDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GPodderSyncService.self) private var sync
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory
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
    @State private var isUnfollowing = false
    @State private var titleMinY = CGFloat.infinity
    @State private var toolbarBottomY: CGFloat = 0
    @State private var showsStudio = false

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
                            .opacity(titleMinY < toolbarBottomY ? 1 : 0)
                            .offset(y: titleMinY < toolbarBottomY ? 0 : 6)
                            .accessibilityHidden(titleMinY >= toolbarBottomY)
                            .accessibilityIdentifier(
                                titleMinY < toolbarBottomY
                                    ? "podcast.detail.collapsedTitle"
                                    : "podcast.detail.collapsedTitle.hidden"
                            )
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                                toolbarBottomY = $0
                            }
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            PodcastActionMenu(
                                episodes: podcastEpisodes,
                                current: player.playback.identity?.episodeID ?? libraryStore.snapshot.current,
                                player: player,
                                isUnfollowing: isUnfollowing,
                                identifierPrefix: "podcast",
                                studioName: studioName(for: podcast),
                                openStudio: { showsStudio = true },
                                unfollow: unfollow
                            )
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("podcast.more")
                    }
                }
                .navigationDestination(isPresented: $showsStudio) {
                    if let author = podcast.author {
                        StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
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
        .task(id: feedID) {
            await sync.syncPodcast(feedID)
        }
        .task(id: podcast?.author) {
            if let author = podcast?.author {
                studioDirectory.load(author: author)
            }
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
                if studioName(for: podcast) != nil {
                    NavigationLink {
                        StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
                    } label: {
                        Text(author)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("podcast.studio")
                } else {
                    Text(author)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
            }
            Text(podcast.title)
                .font(.title.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("podcast.detail.title")
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { minY in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        titleMinY = minY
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

    private func studioName(for podcast: StoredPodcast) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return studioDirectory.podcasts(for: author, library: libraryStore.snapshot.podcasts).count > 1
            ? author : nil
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
        guard !isUnfollowing else { return }
        isUnfollowing = true
        Task { @MainActor in
            defer { isUnfollowing = false }
            do {
                try await libraryStore.unfollow(feedID: feedID)
                dismiss()
            } catch {
                unfollowFailed = true
            }
        }
    }
}

@MainActor
struct PodcastActionMenu: View {
    let episodes: [StoredEpisode]
    let current: EpisodeID?
    let player: PlayerProxy
    let isUnfollowing: Bool
    let identifierPrefix: String
    let studioName: String?
    let openStudio: () -> Void
    let unfollow: () -> Void

    var body: some View {
        let latest = episodes.max {
            ($0.publicationDate ?? .distantPast, $0.id.guid)
                < ($1.publicationDate ?? .distantPast, $1.id.guid)
        }
        let catchUp = catchUpEpisodeIDs

        Button("Play Latest", systemImage: "play.fill") {
            if let latest {
                player.playEpisode(latest.id)
            }
        }
        .accessibilityIdentifier("\(identifierPrefix).playLatest")
        .disabled(latest == nil)

        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            if let latest {
                player.playNext(latest.id)
            }
        }
        .accessibilityIdentifier("\(identifierPrefix).playNext")
        .disabled(latest == nil)

        Button("Queue to Catch Up", systemImage: "text.badge.plus") {
            player.addToQueue(catchUp)
        }
        .accessibilityIdentifier("\(identifierPrefix).queueCatchUp")
        .disabled(catchUp.isEmpty)
        if studioName != nil {
            Button("View Studio", systemImage: "building.2", action: openStudio)
                .accessibilityIdentifier("\(identifierPrefix).viewStudio")
        }

        Divider()

        Button("Unfollow", systemImage: "minus.circle", role: .destructive, action: unfollow)
            .tint(.red)
            .disabled(isUnfollowing)
            .accessibilityIdentifier("\(identifierPrefix).unfollow")
    }

    private var catchUpEpisodeIDs: [EpisodeID] {
        let ordered = episodes.sorted {
            ($0.publicationDate ?? .distantPast, $0.id.guid)
                < ($1.publicationDate ?? .distantPast, $1.id.guid)
        }
        guard !ordered.isEmpty else { return [] }

        var lastListenedIndex: Int?
        var lastListenedAt = Date.distantPast
        for (index, episode) in ordered.enumerated() {
            if let date = episode.lastListenedAt, date >= lastListenedAt {
                lastListenedAt = date
                lastListenedIndex = index
            }
        }
        let start = lastListenedIndex
            ?? ordered.firstIndex(where: { $0.id == current })
            ?? ordered.lastIndex(where: { $0.progress > 0 })
            ?? 0
        let queued = Set(player.queue.map(\.episodeID))
        return ordered[start...].compactMap { episode in
            guard episode.id != current, !queued.contains(episode.id),
                  !ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
            else { return nil }
            return episode.id
        }
    }
}
