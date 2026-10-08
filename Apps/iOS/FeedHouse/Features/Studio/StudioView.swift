import FeedHouseCore
import SwiftUI
import UIKit

struct StudioView: View {
    let name: String
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(StudioDirectory.self) private var studioDirectory
    @Environment(DiscoveryClients.self) private var discoveryClients
    @State private var isTitleCollapsed = false

    init(
        name: String,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.name = name
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    // Top-aligned so a two-line title doesn't push its row neighbour's artwork down.
    private let columns = [
        GridItem(.flexible(), spacing: 16, alignment: .top),
        GridItem(.flexible(), spacing: 16, alignment: .top)
    ]

    /// The studio's shows, newest release first: the directory's date or the library's latest episode.
    private func sortedPodcasts() -> [DirectoryPodcast] {
        let latestByURL = libraryStore.podcasts.reduce(into: [URL: Date]()) { dates, podcast in
            guard let latestID = libraryStore.libraryList.latestEpisodeByFeed[podcast.feedID],
                  let date = libraryStore.episode(id: latestID)?.publicationDate
            else { return }
            dates[podcast.effectiveURL] = date
        }
        return studioDirectory.podcasts(for: name, library: libraryStore.podcasts).sorted {
            let firstDate = max($0.latestReleaseDate ?? .distantPast, latestByURL[$0.feedURL] ?? .distantPast)
            let secondDate = max($1.latestReleaseDate ?? .distantPast, latestByURL[$1.feedURL] ?? .distantPast)
            return firstDate == secondDate
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : firstDate > secondDate
        }
    }

    var body: some View {
        let podcasts = sortedPodcasts()
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.largeTitle.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    // Reports only when the title enters or leaves the visible scroll area, not every frame.
                    .onScrollVisibilityChange(threshold: 0.5) { isVisible in
                        isTitleCollapsed = !isVisible
                    }
                    .accessibilityIdentifier("studio.title")
                Text("\(podcasts.count) \(podcasts.count == 1 ? "podcast" : "podcasts")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
                    .accessibilityIdentifier("studio.count")

                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(podcasts, id: \.feedURL) { podcast in
                        NavigationLink {
                            if let followed = libraryStore.podcast(url: podcast.feedURL) {
                                PodcastDetailView(
                                    feedID: followed.feedID,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            } else {
                                StudioPodcastPreviewView(
                                    feedURL: podcast.feedURL,
                                    client: discoveryClients.rss,
                                    onPlaybackDockScroll: onPlaybackDockScroll
                                )
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                GeometryReader { geometry in
                                    ArtworkView(
                                        url: podcast.artworkURL,
                                        size: geometry.size.width,
                                        accessibilityLabel: "Artwork for \(podcast.title)"
                                    )
                                }
                                .aspectRatio(1, contentMode: .fit)
                                Text(podcast.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("studio.podcast.\(podcast.feedURL.absoluteString)")
                        .accessibilityLabel(podcast.title)
                    }
                }
                .padding(.top, 20)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(name)
                    .font(.headline)
                    .lineLimit(1)
                    .opacity(isTitleCollapsed ? 1 : 0)
                    .accessibilityHidden(!isTitleCollapsed)
                    .accessibilityIdentifier(
                        isTitleCollapsed ? "studio.collapsedTitle" : "studio.collapsedTitle.hidden"
                    )
            }
        }
        .task(id: name) {
            studioDirectory.load(author: name)
        }
    }
}

private struct StudioPodcastPreviewView: View {
    let feedURL: URL
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @State private var viewModel: StudioPodcastPreviewViewModel

    init(
        feedURL: URL,
        client: RSSClient,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void
    ) {
        _viewModel = State(initialValue: StudioPodcastPreviewViewModel(client: client))
        self.feedURL = feedURL
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    var body: some View {
        Group {
            if let preview = viewModel.outcome {
                switch preview {
                case .success(let podcast):
                    PodcastDetailView(
                        podcast: podcast,
                        onFollow: { feedID in viewModel.followed(feedID) },
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                case .failure:
                    ContentUnavailableView {
                        Label("Couldn’t Load Podcast", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Try again to preview this podcast.")
                    } actions: {
                        Button("Try Again") {
                            viewModel.retry(feedURL: feedURL, library: libraryStore)
                        }
                    }
                }
            } else {
                ProgressView("Loading Podcast")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationDestination(item: $viewModel.destination) { route in
            PodcastDetailView(feedID: route.id, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .task(id: feedURL) {
            await viewModel.load(feedURL: feedURL, library: libraryStore)
        }
    }
}

#if DEBUG
#Preview("Studio") {
    PreviewHost { context in
        NavigationStack {
            StudioView(name: context.podcast.author ?? "FeedHouse Studio")
        }
    }
}

#Preview("Studio Podcast Preview - Offline") {
    PreviewHost { context in
        NavigationStack {
            StudioPodcastPreviewView(
                feedURL: URL(string: "https://preview.invalid/unfollowed.xml")!,
                client: context.discoveryClients.rss,
                onPlaybackDockScroll: { _ in }
            )
        }
    }
}
#endif
