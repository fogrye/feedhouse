import PodKnotCore
import SwiftUI
import UIKit

struct PodcastDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(FeedRefreshService.self) private var feedRefresh
    @Environment(EpisodeNotificationService.self) private var notifications
    @AppStorage(NotificationPreferences.enabledPodcastsKey) private var notificationPodcastsData = Data()
    @Environment(PlayerProxy.self) private var player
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
    @State private var toolbarBottomY: CGFloat = 0
    @State private var showsFollowingMenu = false
    private var podcast: StoredPodcast? {
        guard let feedID else { return nil }
        return libraryStore.podcast(feedID: feedID)
    }


    var body: some View {
        Group {
            if let previewPodcast {
                previewDetail(previewPodcast)
            } else if let podcast {
                let podcastEpisodes = viewModel.episodes(for: podcast.feedID, in: libraryStore)
                let hasEpisodeArchive = podcastEpisodes.count > 5
                let displayedEpisodes = viewModel.recentEpisodes(podcastEpisodes)

                ScrollViewReader { proxy in
                List {
                    podcastHeader(podcast, episodes: podcastEpisodes)
                        .plainListRow()

                    episodeSectionTitle("Latest episodes")
                        .id("podcast.detail.latestEpisodes")
                        .accessibilityIdentifier("podcast.detail.latestEpisodes")
                        .plainListRow()
                    if podcastEpisodes.isEmpty {
                        ContentUnavailableView(
                            "No Episodes",
                            systemImage: "rectangle.stack",
                            description: Text("This podcast has no episodes yet.")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .plainListRow()
                    } else {
                        PodcastEpisodeRows(
                            episodes: displayedEpisodes,
                            podcastArtworkURL: podcast.artworkURL,
                            onPlaybackDockScroll: onPlaybackDockScroll
                        )
                    }

                    if hasEpisodeArchive {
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
                .task {
                    guard scrollToLatestEpisodes, !podcastEpisodes.isEmpty else { return }
                    await Task.yield()
                    proxy.scrollTo("podcast.detail.latestEpisodes", anchor: .top)
                }
                }
                .overlayPreferenceValue(FollowingPillAnchorKey.self) { pill in
                    followingMenuOverlay(podcast, pill: pill)
                }
                .animation(.snappy(duration: 0.2), value: showsFollowingMenu)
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
                                isUnfollowing: viewModel.isUnfollowing,
                                identifierPrefix: "podcast",
                                studioName: viewModel.studioName(for: podcast, directory: studioDirectory, library: libraryStore),
                                openStudio: { viewModel.showsStudio = true }
                            )
                            Divider()
                            Button("About this podcast", systemImage: "info.circle") {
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
            Text("Allow notifications for PodKnot to get new episode alerts.")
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
        .alert("Couldn’t Follow Podcast", isPresented: $viewModel.followFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this preview.")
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
            onAuthorTap: viewModel.studioName(for: podcast, directory: studioDirectory, library: libraryStore) == nil
                ? nil : { viewModel.showsStudio = true },
            // The title moves every scroll frame; only crossing under the toolbar may rebuild this page.
            onTitleMinY: { minY in
                let collapsed = minY < toolbarBottomY
                guard collapsed != isTitleCollapsed else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    isTitleCollapsed = collapsed
                }
            },
            status: { followingMenu(podcast) },
            extra: { EmptyView() }
        )
    }


    private func followingMenu(_ podcast: StoredPodcast) -> some View {
        Button {
            showsFollowingMenu = true
        } label: {
            HStack(spacing: 6) {
                Text("Following")
                    .font(.body)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.tint)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.tint.opacity(0.12), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Following")
        .accessibilityIdentifier("podcast.detail.following")
        .anchorPreference(key: FollowingPillAnchorKey.self, value: .bounds) { $0 }
    }

    /// The Following menu, drawn under the pill like the design (no popover arrow) over a light dim that closes it.
    @ViewBuilder
    private func followingMenuOverlay(_ podcast: StoredPodcast, pill: Anchor<CGRect>?) -> some View {
        if showsFollowingMenu, let pill {
            let notifies = NotificationPreferences.decode(notificationPodcastsData)?.contains(podcast.podcastGUID) ?? false
            GeometryReader { proxy in
                let rect = proxy[pill]
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.08)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { showsFollowingMenu = false }
                        .accessibilityHidden(true)
                    VStack(spacing: 0) {
                        Button {
                            showsFollowingMenu = false
                            viewModel.toggleNotifications(for: podcast.feedID, enabled: !notifies,
                                                          notifications: notifications, refresh: feedRefresh)
                        } label: {
                            FollowingMenuRow(title: "New Episode Alerts", systemImage: notifies ? "checkmark" : nil)
                        }
                        .disabled(viewModel.isChangingNotifications)
                        .accessibilityValue(notifies ? "On" : "Off")
                        .accessibilityIdentifier("podcast.notifications.toggle")
                        PodcastAutoDownloadToggle(podcastGUID: podcast.podcastGUID) { showsFollowingMenu = false }
                        Divider()
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        Button(role: .destructive) {
                            showsFollowingMenu = false
                            viewModel.unfollow(podcast.feedID, library: libraryStore,
                                               notifications: notifications, onSuccess: { dismiss() })
                        } label: {
                            FollowingMenuRow(title: "Unfollow", systemImage: "minus.circle")
                                .foregroundStyle(.red)
                        }
                        .disabled(viewModel.isUnfollowing)
                        .accessibilityIdentifier("podcast.unfollow")
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 6)
                    .frame(width: 250)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 16, y: 8)
                    .offset(x: max(16, rect.maxX - 250), y: rect.maxY + 8)
                    .transition(.scale(scale: 0.8, anchor: .topTrailing).combined(with: .opacity))
                }
            }
        }
    }

    private func episodeSummary(for episodes: [StoredEpisode]) -> String {
        "\(episodes.count) \(episodes.count == 1 ? "episode" : "episodes")"
    }

}

private struct FollowingPillAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// A row of the Following menu: a fixed icon slot (a checkmark, an icon or nothing) and a title, inset 16pt on each side.
struct FollowingMenuRow: View {
    let title: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage ?? "checkmark")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 20, height: 20)
                .opacity(systemImage == nil ? 0 : 1)
            Text(title)
                .font(.body)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .contentShape(Rectangle())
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
                            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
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
    var unfollow: (() -> Void)?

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

        if let unfollow {
            Divider()

            Button("Unfollow", systemImage: "minus.circle", role: .destructive, action: unfollow)
                .tint(.red)
                .disabled(isUnfollowing)
                .accessibilityIdentifier("\(identifierPrefix).unfollow")
        }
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
                episodes: [context.episode],
                current: context.player.playback.identity?.episodeID,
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
