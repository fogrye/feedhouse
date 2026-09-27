import PodKnotCore
import SwiftUI
import UIKit

struct PodcastDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(FeedRefreshService.self) private var feedRefresh
    @Environment(EpisodeNotificationService.self) private var notifications
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory
    let feedID: FeedID?
    let previewPodcast: Podcast?
    let previewCategories: [PodcastCategory]
    let onFollow: ((FeedID) -> Void)?
    let scrollToLatestEpisodes: Bool
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        feedID: FeedID,
        scrollToLatestEpisodes: Bool = false,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.scrollToLatestEpisodes = scrollToLatestEpisodes
        self.feedID = feedID
        self.previewPodcast = nil
        self.previewCategories = []
        self.onFollow = nil
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    init(
        podcast: Podcast,
        previewCategories: [PodcastCategory] = [],
        onFollow: @escaping (FeedID) -> Void,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.feedID = nil
        self.previewPodcast = podcast
        self.previewCategories = previewCategories
        self.onFollow = onFollow
        self.scrollToLatestEpisodes = false
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @State private var unfollowFailed = false
    @State private var isUnfollowing = false
    @State private var followFailed = false
    @State private var isFollowing = false
    @State private var titleMinY = CGFloat.infinity
    @State private var toolbarBottomY: CGFloat = 0
    @State private var showsStudio = false
    @State private var showsAbout = false

    @State private var notificationChangeFailed = false
    @State private var notificationPermissionDenied = false
    @State private var isChangingNotifications = false
    private var podcast: StoredPodcast? {
        guard let feedID else { return nil }
        return libraryStore.podcast(feedID: feedID)
    }

    private var episodes: [StoredEpisode] {
        guard let feedID else { return [] }
        return libraryStore.snapshot.episodes.filter { $0.id.feedID == feedID }
    }

    var body: some View {
        Group {
            if let previewPodcast {
                previewDetail(previewPodcast)
            } else if let podcast {
                let podcastEpisodes = episodes
                let hasEpisodeArchive = podcastEpisodes.count > 5
                let displayedEpisodes = RecentEpisodeRules.newestFirst(podcastEpisodes)
                    .prefix(5)
                    .map(\.element)

                ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        podcastHeader(podcast, episodes: podcastEpisodes)

                        episodeSectionTitle("Latest episodes")
                            .id("podcast.detail.latestEpisodes")
                            .accessibilityIdentifier("podcast.detail.latestEpisodes")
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
                        }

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
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
                .task {
                    guard scrollToLatestEpisodes, !podcastEpisodes.isEmpty else { return }
                    await Task.yield()
                    proxy.scrollTo("podcast.detail.latestEpisodes", anchor: .top)
                }
                }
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
                            Button("About this podcast", systemImage: "info.circle") {
                                showsAbout = true
                            }
                            .accessibilityIdentifier("podcast.detail.about")
                            if let feedID {
                                Button(
                                    "New Episode Notifications",
                                    systemImage: podcast.notificationsEnabled ? "bell.fill" : "bell.slash"
                                ) {
                                    toggleNotifications(for: feedID, enabled: !podcast.notificationsEnabled)
                                }
                                .disabled(isChangingNotifications)
                                .accessibilityValue(podcast.notificationsEnabled ? "On" : "Off")
                                .accessibilityIdentifier("podcast.notifications.toggle")
                                if let checked = podcast.lastFeedCheckedAt {
                                    Text("Feed last checked: \(checked.formatted(date: .abbreviated, time: .shortened))")
                                }
                                if let next = podcast.nextFeedAttemptAt {
                                    Text("Next feed attempt: \(next.formatted(date: .abbreviated, time: .shortened))")
                                }
                                Text(notificationStatusDescription)
                                Divider()
                            }
                            Divider()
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
                .navigationDestination(for: EpisodeID.self) { episodeID in
                    EpisodeDetailView(
                        episodeID: episodeID,
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                }
                .navigationDestination(isPresented: $showsAbout) {
                    PodcastAboutView(
                        title: podcast.title, description: podcast.description,
                        categories: podcast.categories, websiteURL: podcast.websiteURL,
                        copyright: podcast.copyright
                    )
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
        .alert("Couldn’t Change Notifications", isPresented: $notificationChangeFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again.")
        }
        .alert("Notifications blocked in iOS Settings", isPresented: $notificationPermissionDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .accessibilityIdentifier("podcast.notifications.openSettings")
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Episode discovery continues, but alerts require notification permission.")
                .accessibilityIdentifier("podcast.notifications.denied")
        }
        .task(id: feedID) {
            if let feedID {
                _ = await notifications.authorizationStatus()
                _ = await feedRefresh.refresh(feedID: feedID, reason: .detail)
            }
        }
        .task(id: podcast?.author) {
            if let author = podcast?.author {
                studioDirectory.load(author: author)
            }
        }
    }

    private func previewDetail(_ podcast: Podcast) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                PodcastOverviewHeader(
                    title: podcast.title,
                    author: podcast.author,
                    artworkURL: podcast.artworkURL,
                    episodeSummary: "\(podcast.episodes.count) \(podcast.episodes.count == 1 ? "episode" : "episodes")",
                    categories: podcast.categories.isEmpty ? previewCategories : podcast.categories,
                    websiteURL: podcast.websiteURL
                ) {
                    Button("Follow", action: follow)
                        .buttonStyle(.bordered)
                        .disabled(isFollowing)
                        .accessibilityIdentifier("podcast.follow")
                        .accessibilityLabel("Follow \(podcast.title)")
                } extra: {
                    if let description = podcast.description,
                       !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        EpisodeNotesText(
                            notes: description,
                            accessibilityIdentifier: "podcast.preview.description"
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                episodeSectionTitle("Episodes")
                    .accessibilityAddTraits(.isHeader)
                if podcast.episodes.isEmpty {
                    ContentUnavailableView("No Episodes", systemImage: "rectangle.stack",
                                           description: Text("This podcast has no episodes yet."))
                } else {
                    ForEach(podcast.episodes.sorted {
                        ($0.publicationDate ?? .distantPast, $0.guid)
                            > ($1.publicationDate ?? .distantPast, $1.guid)
                    }, id: \.guid) { episode in
                        NavigationLink {
                            PodcastPreviewEpisodeDetailView(podcast: podcast, episode: episode)
                        } label: {
                            EpisodeRow(
                                title: episode.title,
                                subtitle: previewEpisodeMetadata(episode),
                                artworkURL: episode.artworkURL ?? podcast.artworkURL,
                                state: .available,
                                showsAction: false
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("podcast.preview.episode")
                        Divider().padding(.leading, 88)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("podcast.preview")
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t Follow Podcast", isPresented: $followFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this preview.")
        }
    }

    private func follow() {
        guard let previewPodcast, !isFollowing else { return }
        isFollowing = true
        Task { @MainActor in
            defer { isFollowing = false }
            do {
                let feedID: FeedID
                switch try await libraryStore.follow(previewPodcast) {
                case .followed(let id), .alreadyFollowing(let id):
                    feedID = id
                }
                onFollow?(feedID)
            } catch {
                followFailed = true
            }
        }
    }

    private func episodeSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.body)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }

    private func podcastHeader(_ podcast: StoredPodcast, episodes: [StoredEpisode]) -> some View {
        PodcastOverviewHeader(
            title: podcast.title,
            author: podcast.author,
            artworkURL: podcast.artworkURL,
            episodeSummary: episodeSummary(for: episodes),
            categories: podcast.categories,
            onAuthorTap: studioName(for: podcast) == nil ? nil : { showsStudio = true },
            onTitleMinY: { minY in
                withAnimation(.easeInOut(duration: 0.2)) {
                    titleMinY = minY
                }
            },
            status: {
                Text("Following")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .accessibilityIdentifier("podcast.detail.following")
            },
            extra: { EmptyView() }
        )
    }

    private func studioName(for podcast: StoredPodcast) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return studioDirectory.podcasts(for: author, library: libraryStore.snapshot.podcasts).count > 1
            ? author : nil
    }

    private func episodeSummary(for episodes: [StoredEpisode]) -> String {
        "\(episodes.count) \(episodes.count == 1 ? "episode" : "episodes")"
    }

    private var notificationStatusDescription: String {
        switch notifications.permissionStatus {
        case .authorized, .provisional, .ephemeral: "Alerts allowed"
        case .denied: "Alerts blocked in iOS Settings"
        default: "Notification permission not requested"
        }
    }

    private func toggleNotifications(for feedID: FeedID, enabled: Bool) {
        guard !isChangingNotifications else { return }
        isChangingNotifications = true
        Task { @MainActor in
            defer { isChangingNotifications = false }
            do {
                let permission = try await notifications.setEnabled(enabled, for: feedID)
                if enabled {
                    if permission == .denied { notificationPermissionDenied = true }
                    _ = await feedRefresh.refresh(feedID: feedID, reason: .notificationBaseline)
                }
            } catch {
                notificationChangeFailed = true
            }
        }
    }

    private func unfollow() {
        guard let feedID, !isUnfollowing else { return }
        isUnfollowing = true
        Task { @MainActor in
            defer { isUnfollowing = false }
            do {
                try await libraryStore.unfollow(feedID: feedID)
                await notifications.suppressPending(for: feedID)
                dismiss()
            } catch {
                unfollowFailed = true
            }
        }
    }
}

struct PodcastOverviewHeader<Status: View, Extra: View>: View {
    let title: String
    let author: String?
    let artworkURL: URL?
    let episodeSummary: String
    let categories: [PodcastCategory]
    let websiteURL: URL?
    let onAuthorTap: (() -> Void)?
    let onTitleMinY: ((CGFloat) -> Void)?
    let status: Status
    let extra: Extra

    init(
        title: String,
        author: String?,
        artworkURL: URL?,
        episodeSummary: String,
        categories: [PodcastCategory],
        websiteURL: URL? = nil,
        onAuthorTap: (() -> Void)? = nil,
        onTitleMinY: ((CGFloat) -> Void)? = nil,
        @ViewBuilder status: () -> Status,
        @ViewBuilder extra: () -> Extra
    ) {
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.episodeSummary = episodeSummary
        self.categories = categories
        self.websiteURL = websiteURL
        self.onAuthorTap = onAuthorTap
        self.onTitleMinY = onTitleMinY
        self.status = status()
        self.extra = extra()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ArtworkView(
                url: artworkURL,
                size: 160,
                accessibilityLabel: "Artwork for \(title)"
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(artworkURL == nil ? "Artwork unavailable" : "Artwork for \(title)")
            .accessibilityValue(artworkURL == nil ? "Unavailable" : "Available")
            .accessibilityIdentifier("podcast.detail.artwork")
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                if let author, !author.isEmpty {
                    if let onAuthorTap {
                        Button(action: onAuthorTap) {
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

                Text(title)
                    .font(.title.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("podcast.detail.title")
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { minY in
                        onTitleMinY?(minY)
                    }

                HStack(alignment: .center, spacing: 12) {
                    Text(episodeSummary)
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    status
                }

                extra

                if !categories.isEmpty {
                    Text(categories.map(\.displayName).joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("podcast.detail.categories")
                }

                if let websiteURL {
                    Link("Visit website ↗", destination: websiteURL)
                        .font(.subheadline)
                        .accessibilityIdentifier("podcast.detail.website")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
    }
}

struct PodcastAboutView: View {
    let title: String
    let description: String?
    let categories: [PodcastCategory]
    let websiteURL: URL?
    let copyright: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Text("About This Podcast")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 20) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    if let description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        EpisodeNotesText(
                            notes: description,
                            accessibilityIdentifier: "podcast.detail.description"
                        )
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("No description available.")
                            .foregroundStyle(.secondary)
                    }
                    if !categories.isEmpty {
                        Text(categories.map(\.displayName).joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("podcast.about.categories")
                    }
                    if let websiteURL {
                        Link(destination: websiteURL) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Visit website ↗")
                                if let host = websiteURL.host {
                                    Text(host)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("podcast.about.website")
                    }
                    if let copyright, !copyright.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Divider()
                            Text("Copyright")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(copyright)
                                .accessibilityIdentifier("podcast.detail.copyright")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private func previewEpisodeMetadata(_ episode: Episode) -> String? {
    let date = episode.publicationDate.map { EpisodeRowPresentation.relativeDate($0) }
    let minutes = episode.duration.flatMap { duration -> String? in
        guard duration.isFinite, duration > 0 else { return nil }
        return "\(Int(ceil(duration / 60))) min"
    }
    let parts = [date, minutes].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

private struct PodcastPreviewEpisodeDetailView: View {
    let podcast: Podcast
    let episode: Episode
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue

    private var chapterTimestampWidth: CGFloat {
        durationDisplayStyleRawValue == DurationDisplayStyle.minutes.rawValue ? 58 : 70
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                EpisodeDetailHeader(
                    title: episode.title,
                    metadata: [
                        episode.publicationDate?.formatted(date: .abbreviated, time: .omitted),
                        episode.duration.map(PlaybackProgressFormat.time)
                    ].compactMap { $0 }.joined(separator: " · ")
                ) {
                    ArtworkView(
                        url: episode.artworkURL ?? podcast.artworkURL,
                        size: 40,
                        accessibilityLabel: "Artwork for \(episode.title)"
                    )
                } podcastName: {
                    Text(podcast.title)
                        .font(.subheadline.weight(.semibold))
                } publisher: {
                    if let author = podcast.author ?? episode.author, !author.isEmpty {
                        Text(author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if let notes = episode.description, !notes.isEmpty {
                    EpisodeAboutSection(notes: notes)
                        .padding(.top, 22)
                }

                if episode.chapters.isEmpty {
                    EpisodeChaptersUnavailable()
                        .padding(.top, 20)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        EpisodeSectionLabel(title: "CHAPTERS")
                        VStack(spacing: 0) {
                            ForEach(Array(episode.chapters.enumerated()), id: \.offset) { index, chapter in
                                ChapterRowContent(
                                    chapter: chapter,
                                    active: false,
                                    layout: .episodeDetail(timestampWidth: chapterTimestampWidth)
                                )
                                if index < episode.chapters.endIndex - 1 {
                                    Divider().padding(.horizontal, 16)
                                }
                            }
                        }
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .padding(.horizontal, -4)
                    }
                    .padding(.top, 10)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("podcast.preview.episode.detail")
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
        let recent = RecentEpisodeRules.newestFirst(episodes)
            .prefix { !RecentEpisodeRules.isListened($0.element) }
        guard !recent.isEmpty else { return [] }

        let queued = Set(player.queue.map(\.episodeID))
        return recent.sorted { lhs, rhs in
            (lhs.element.publicationDate ?? .distantPast, lhs.element.id.guid)
                < (rhs.element.publicationDate ?? .distantPast, rhs.element.id.guid)
        }.compactMap { _, episode in
            guard episode.id != current, !queued.contains(episode.id) else { return nil }
            return episode.id
        }
    }
}
