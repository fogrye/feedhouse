import FeedHouseCore
import SwiftUI
import UIKit

struct PodcastDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(FeedRefreshService.self) private var feedRefresh
    @Environment(EpisodeNotificationService.self) private var notifications
    @Environment(PlayerProxy.self) private var player
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(StudioDirectory.self) private var studioDirectory
    let feedID: FeedID?
    let previewPodcast: Podcast?
    let previewCategories: [PodcastCategory]
    let onFollow: ((FeedID) -> Void)?
    let scrollToLatestEpisodes: Bool
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void
    @State private var viewModel = PodcastDetailViewModel()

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

    @State private var isTitleCollapsed = false
    private var podcast: StoredPodcast? {
        guard let feedID else { return nil }
        return libraryStore.podcast(feedID: feedID)
    }


    var body: some View {
        Group {
            if let previewPodcast {
                previewDetail(previewPodcast)
            } else if let podcast {
                let episodeCount = libraryStore.feedSummaries[podcast.feedID]?.total ?? 0
                let hasEpisodeArchive = episodeCount > RecentEpisodes.latestPerFeed

                ScrollViewReader { proxy in
                List {
                    podcastHeader(podcast, episodeCount: episodeCount)
                        .plainListRow()
                    if let match = GroupSuggestions.bannerMatch(
                        for: podcast, followed: libraryStore.podcasts,
                        groups: groupLibrary.groups, dismissedPodcasts: groupLibrary.dismissedBannerPodcasts
                    ) {
                        GroupSuggestionBanner(
                            title: "Add to \(match.groupName)?",
                            subtitle: "Matches its \(match.category) podcasts",
                            groupName: match.groupName,
                            onAdd: { groupLibrary.addPodcast(podcast.podcastGUID, to: match.groupID) },
                            onDismiss: { groupLibrary.dismissBanner(podcastGUID: podcast.podcastGUID) }
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .plainListRow()
                    }

                    episodeSectionTitle("Latest episodes")
                        .id("podcast.detail.latestEpisodes")
                        .accessibilityIdentifier("podcast.detail.latestEpisodes")
                        .plainListRow()
                    if episodeCount == 0 {
                        ContentUnavailableView(
                            "No Episodes",
                            systemImage: "rectangle.stack",
                            description: Text("This podcast has no episodes yet.")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .plainListRow()
                    } else {
                        PodcastLatestEpisodeRows(
                            feedID: podcast.feedID,
                            podcastArtworkURL: podcast.artworkURL,
                            onPlaybackDockScroll: onPlaybackDockScroll
                        )
                    }

                    if hasEpisodeArchive {
                        HStack {
                            Text("See all \(episodeCount) episodes")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .frame(width: 370, height: 48)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule(style: .continuous)
                        )
                        // A hidden link keeps List from adding its own disclosure chevron.
                        .background {
                            NavigationLink {
                                PodcastEpisodesView(
                                    feedID: podcast.feedID,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            } label: {
                                EmptyView()
                            }
                            .opacity(0)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("podcast.detail.seeAllEpisodes")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 16)
                        .plainListRow()
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
                .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
                .refreshable { _ = await feedRefresh.refreshFeedNow(podcast.feedID) }
                .task {
                    guard scrollToLatestEpisodes, episodeCount > 0 else { return }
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
                            .opacity(isTitleCollapsed ? 1 : 0)
                            .offset(y: isTitleCollapsed ? 0 : 6)
                            .accessibilityHidden(!isTitleCollapsed)
                            .accessibilityIdentifier(
                                isTitleCollapsed
                                    ? "podcast.detail.collapsedTitle"
                                    : "podcast.detail.collapsedTitle.hidden"
                            )
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            PodcastActionMenu(
                                feedID: podcast.feedID,
                                player: player,
                                isUnfollowing: viewModel.isUnfollowing,
                                identifierPrefix: "podcast",
                                studioName: viewModel.studioName(for: podcast, directory: studioDirectory, library: libraryStore),
                                openStudio: { viewModel.showsStudio = true }
                            )
                            Divider()
                            Button("Add to Group…", systemImage: "plus") {
                                viewModel.showsAddToGroup = true
                            }
                            .accessibilityIdentifier("podcast.addToGroup")
                            Button("About This Podcast", systemImage: "info.circle") {
                                viewModel.showsAbout = true
                            }
                            .accessibilityIdentifier("podcast.detail.about")
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .accessibilityLabel("More")
                        .accessibilityIdentifier("podcast.more")
                    }
                }
                .sheet(isPresented: $viewModel.showsAddToGroup) {
                    AddToGroupSheet(podcastGUID: podcast.podcastGUID, podcastTitle: podcast.title)
                }
                .navigationDestination(isPresented: $viewModel.showsStudio) {
                    if let author = podcast.author {
                        StudioView(name: author, onPlaybackDockScroll: onPlaybackDockScroll)
                    }
                }
                .navigationDestination(isPresented: $viewModel.showsAbout) {
                    PodcastAboutView(
                        title: podcast.title, description: podcast.description,
                        categories: podcast.categories, websiteURL: podcast.websiteURL,
                        publisher: podcast.author, copyright: podcast.copyright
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
        .alert("Couldn’t Unfollow Podcast", isPresented: $viewModel.unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this podcast.")
        }
        .alert("Couldn’t Change Notifications", isPresented: $viewModel.notificationChangeFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again.")
        }
        .alert("Notifications blocked in iOS Settings", isPresented: $viewModel.notificationPermissionDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .accessibilityIdentifier("podcast.notifications.openSettings")
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Allow notifications for FeedHouse to get new episode alerts.")
                .accessibilityIdentifier("podcast.notifications.denied")
        }
        .task(id: feedID) {
            if let feedID {
                await viewModel.load(feedID: feedID, notifications: notifications, refresh: feedRefresh)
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
                    Button {
                        viewModel.follow(podcast, library: libraryStore, onFollow: onFollow)
                    } label: {
                        Text("Follow")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(.tint, in: Capsule(style: .continuous))
                    }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isFollowing)
                        .opacity(viewModel.isFollowing ? 0.5 : 1)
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
                    ForEach(viewModel.previewEpisodes(podcast), id: \.guid) { episode in
                        HStack(spacing: 0) {
                            NavigationLink {
                                PodcastPreviewEpisodeDetailView(podcast: podcast, episode: episode, viewModel: viewModel)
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
                            PreviewEpisodePlayButton(podcast: podcast, episode: episode, viewModel: viewModel)
                                .padding(.trailing, 8)
                        }
                        Divider().padding(.leading, 88)
                    }
                }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("podcast.preview")
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t Follow Podcast", isPresented: $viewModel.followFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this preview.")
        }
        .alert("Couldn’t Play Episode", isPresented: $viewModel.previewPlaybackFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }


    private func episodeSectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }

    private func podcastHeader(_ podcast: StoredPodcast, episodeCount: Int) -> some View {
        PodcastOverviewHeader(
            title: podcast.title,
            author: podcast.author,
            artworkURL: podcast.artworkURL,
            episodeSummary: "\(episodeCount) \(episodeCount == 1 ? "episode" : "episodes")",
            categories: podcast.categories,
            onAuthorTap: viewModel.studioName(for: podcast, directory: studioDirectory, library: libraryStore) == nil
                ? nil : { viewModel.showsStudio = true },
            onTitleVisibilityChange: { isVisible in
                withAnimation(.easeInOut(duration: 0.2)) {
                    isTitleCollapsed = !isVisible
                }
            },
            status: {
                FollowingMenu(feedID: podcast.feedID, podcastGUID: podcast.podcastGUID,
                              viewModel: viewModel, onUnfollowed: { dismiss() })
            },
            extra: { EmptyView() }
        )
    }
}

/// The podcast's latest episodes, read in their own view so a change to one of them (progress saved while it
/// plays) redraws these rows and not the page's header and menus.
private struct PodcastLatestEpisodeRows: View {
    @Environment(LibraryStore.self) private var libraryStore
    let feedID: FeedID
    let podcastArtworkURL: URL?
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    var body: some View {
        PodcastEpisodeRows(
            episodes: PodcastDetailViewModel.latestEpisodes(for: feedID, in: libraryStore),
            podcastArtworkURL: podcastArtworkURL,
            onPlaybackDockScroll: onPlaybackDockScroll
        )
    }
}

/// The Following pill. A native menu, so it grows out of the pill and covers it with the system's glass morph.
/// It is its own view so toggling its settings redraws only the menu, not the podcast page and its episodes.
struct FollowingMenu: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(FeedRefreshService.self) private var feedRefresh
    @Environment(EpisodeNotificationService.self) private var notifications
    @AppStorage(NotificationPreferences.enabledPodcastsKey) private var notificationPodcastsData = Data()

    let feedID: FeedID
    let podcastGUID: String
    let viewModel: PodcastDetailViewModel
    let onUnfollowed: @MainActor () -> Void

    var body: some View {
        let notifies = NotificationPreferences.decode(notificationPodcastsData)?.contains(podcastGUID) ?? false
        Menu {
            // Buttons rather than Toggles, so checkmarks share the icon column with Unfollow's icon and titles line up.
            Button {
                viewModel.toggleNotifications(for: feedID, enabled: !notifies,
                                              notifications: notifications, refresh: feedRefresh)
            } label: {
                FollowingMenuLabel(title: "New Episode Alerts", isOn: notifies)
            }
            .tint(.primary)
            .disabled(viewModel.isChangingNotifications)
            .accessibilityValue(notifies ? "On" : "Off")
            .accessibilityIdentifier("podcast.notifications.toggle")
            PodcastAutoDownloadToggle(podcastGUID: podcastGUID, feedID: feedID)
            PodcastSpeedPicker(
                podcastGUID: podcastGUID, title: "Playback Speed", accessibilityIdentifier: "podcast.playbackSpeed"
            )
            .tint(.primary)
            PodcastSectionMenu(podcastGUID: podcastGUID)
            Divider()
            Button("Unfollow", systemImage: "minus.circle", role: .destructive) {
                viewModel.unfollow(feedID, library: libraryStore,
                                   notifications: notifications, onSuccess: onUnfollowed)
            }
            // The app tint would otherwise turn the destructive icon teal.
            .tint(.red)
            .disabled(viewModel.isUnfollowing)
            .accessibilityIdentifier("podcast.unfollow")
        } label: {
            HStack(spacing: 6) {
                Text("Following")
                    .font(.body)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(AppTheme.labelAccent)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.tint.opacity(0.12), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Following")
        .accessibilityIdentifier("podcast.detail.following")
    }
}

/// A Following menu item: a checkmark when on, otherwise a blank icon slot the menu keeps aligned.
struct FollowingMenuLabel: View {
    let title: String
    let isOn: Bool

    var body: some View {
        if isOn {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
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
    let onTitleVisibilityChange: ((Bool) -> Void)?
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
        onTitleVisibilityChange: ((Bool) -> Void)? = nil,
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
        self.onTitleVisibilityChange = onTitleVisibilityChange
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
                    // Reports only when the title enters or leaves the visible scroll area, not every frame.
                    .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                        onTitleVisibilityChange?(isVisible)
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
    let publisher: String?
    let copyright: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("About This Podcast")
                    .font(.largeTitle.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 4)

                VStack(alignment: .leading, spacing: 16) {
                    Text(title)
                        .font(.title2)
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
                }

                if let websiteURL {
                    Link("Visit Website ↗", destination: websiteURL)
                        .padding(.top, 8)
                        .accessibilityIdentifier("podcast.about.website")
                }

                if metadataRows.isEmpty == false {
                    VStack(spacing: 0) {
                        ForEach(Array(metadataRows.enumerated()), id: \.offset) { index, row in
                            if index > 0 {
                                Divider()
                            }
                            LabeledContent {
                                Text(row.value)
                                    .multilineTextAlignment(.trailing)
                                    .accessibilityIdentifier(row.identifier)
                            } label: {
                                Text(row.label)
                            }
                            .padding(.vertical, 14)
                        }
                    }
                    .padding(.horizontal, 20)
                    .background(
                        Color(uiColor: .secondarySystemGroupedBackground),
                        in: .rect(cornerRadius: 26, style: .continuous)
                    )
                    .padding(.top, 20)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var metadataRows: [(label: LocalizedStringKey, value: String, identifier: String)] {
        var rows: [(label: LocalizedStringKey, value: String, identifier: String)] = []
        if let publisher, !publisher.isEmpty {
            rows.append(("Publisher", publisher, "podcast.about.publisher"))
        }
        if let copyright, !copyright.isEmpty {
            rows.append(("Copyright", copyright, "podcast.detail.copyright"))
        }
        return rows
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

/// Plays or pauses an episode of a podcast that isn't followed. Reads the player on its own, so playback changes
/// redraw only the button.
private struct PreviewEpisodePlayButton: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    let podcast: Podcast
    let episode: Episode
    let viewModel: PodcastDetailViewModel

    var body: some View {
        let state: EpisodeRowState = viewModel.isPlayingPreview(episode, player: player) ? .playing(progress: 0) : .available
        Button {
            viewModel.playPreview(episode, of: podcast, library: libraryStore, player: player)
        } label: {
            EpisodeRowActionLabel(state: state)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("\(state.actionLabel) \(episode.title)")
        .accessibilityIdentifier("podcast.preview.episode.play")
    }
}

private struct PodcastPreviewEpisodeDetailView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    let podcast: Podcast
    let episode: Episode
    let viewModel: PodcastDetailViewModel
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue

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

                Button {
                    viewModel.playPreview(episode, of: podcast, library: libraryStore, player: player)
                } label: {
                    Text(viewModel.isPlayingPreview(episode, player: player) ? "Pause" : "Play")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 18)
                .accessibilityIdentifier("podcast.preview.episode.detail.play")
                if let notes = episode.description, !notes.isEmpty {
                    EpisodeAboutSection(notes: notes)
                        .padding(.top, 22)
                }

                if episode.chapters.isEmpty {
                    EpisodeChaptersUnavailable()
                        .padding(.top, 20)
                } else {
                    EpisodeChapterCard(
                        chapters: episode.chapters,
                        timestampWidth: EpisodeChapterCard.timestampWidth(styleRawValue: durationDisplayStyleRawValue)
                    )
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
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(UpNextPlanner.self) private var planner
    /// Episodes are looked up only when an action runs, so rendering the menu costs nothing on large podcasts.
    let feedID: FeedID
    let player: PlayerProxy
    let isUnfollowing: Bool
    let identifierPrefix: String
    let studioName: String?
    let openStudio: () -> Void
    var unfollow: (() -> Void)?

    var body: some View {
        // The counts come with the recent pool, so enabling the items doesn't read the podcast's episodes.
        let counts = libraryStore.feedSummaries[feedID]
        Button("Play Latest", systemImage: "play.fill") {
            if let latest = latestEpisode() { player.playEpisode(latest) }
        }
        .accessibilityIdentifier("\(identifierPrefix).playLatest")
        .disabled((counts?.total ?? 0) == 0)

        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            if let latest = latestEpisode() { player.playNext(latest) }
        }
        .accessibilityIdentifier("\(identifierPrefix).playNext")
        .disabled((counts?.total ?? 0) == 0)

        Button("Catch Up", systemImage: "text.badge.plus") {
            if let start = planner.catchUpStart(for: feedID) { planner.startCatchUp(feedID: feedID, from: start) }
        }
        .accessibilityIdentifier("\(identifierPrefix).queueCatchUp")
        .disabled((counts?.catchUp ?? 0) == 0)
        if studioName != nil {
            Button("View Studio", systemImage: "building.2", action: openStudio)
                .accessibilityIdentifier("\(identifierPrefix).viewStudio")
        }

        if let unfollow {
            Divider()

            Button("Unfollow", systemImage: "minus.circle", role: .destructive, action: unfollow)
                .tint(.red)
                .disabled(isUnfollowing)
                .accessibilityIdentifier("\(identifierPrefix).unfollow")
        }
    }

    private func episodes() -> [StoredEpisode] {
        // swiftlint:disable:next view_all_episodes - read when a menu action runs, not while drawing
        libraryStore.allEpisodes.filter { $0.id.feedID == feedID }
    }

    private func latestEpisode() -> EpisodeID? {
        episodes().max {
            ($0.publicationDate ?? .distantPast, $0.id.guid)
                < ($1.publicationDate ?? .distantPast, $1.id.guid)
        }?.id
    }
}

#if DEBUG
#Preview("Podcast Detail") {
    PreviewHost { context in
        NavigationStack {
            PodcastDetailView(feedID: context.podcast.feedID)
        }
    }
}

#Preview("Podcast Header") {
    PreviewHost { context in
        ScrollView {
            PodcastOverviewHeader(
                title: context.podcast.title,
                author: context.podcast.author,
                artworkURL: context.podcast.artworkURL,
                episodeSummary: "12 episodes",
                categories: context.podcast.categories,
                websiteURL: context.podcast.websiteURL
            ) {
                Label("Following", systemImage: "checkmark.circle.fill")
            } extra: {
                Text("New episodes every week").foregroundStyle(.secondary)
            }
        }
    }
}

#Preview("Podcast About") {
    PreviewHost { context in
        NavigationStack {
            PodcastAboutView(
                title: context.podcast.title,
                description: context.podcast.description,
                categories: context.podcast.categories,
                websiteURL: context.podcast.websiteURL,
                publisher: context.podcast.author,
                copyright: context.podcast.copyright
            )
        }
    }
}

#Preview("Podcast Actions") {
    PreviewHost { context in
        Menu("Podcast Actions", systemImage: "ellipsis") {
            PodcastActionMenu(
                feedID: context.episode.id.feedID,
                player: context.player,
                isUnfollowing: false,
                identifierPrefix: "preview.podcast",
                studioName: context.podcast.author,
                openStudio: {},
                unfollow: {}
            )
        }
        .padding()
    }
}
#endif
