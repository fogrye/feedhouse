import PodKnotCore
import SwiftUI
import UIKit

struct StudioView: View {
    let name: String
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(StudioDirectory.self) private var studioDirectory
    @Environment(DiscoveryClients.self) private var discoveryClients
    @State private var viewModel = StudioViewModel()
    @State private var isTitleCollapsed = false
    @State private var toolbarBottomY: CGFloat = 0

    init(
        name: String,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.name = name
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        let podcasts = viewModel.podcasts(for: name, directory: studioDirectory, library: libraryStore)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.largeTitle.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    // The title moves every scroll frame; only crossing under the toolbar may rebuild this page.
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { minY in
                        let collapsed = minY < toolbarBottomY
                        if collapsed != isTitleCollapsed { isTitleCollapsed = collapsed }
                    }
                    .accessibilityIdentifier("studio.title")
                Text("\(podcasts.count) \(podcasts.count == 1 ? "podcast" : "podcasts")")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                    .accessibilityIdentifier("studio.count")

                LazyVGrid(columns: columns, alignment: .leading, spacing: 32) {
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
                                    .font(.body)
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
                .padding(.top, 28)
            }
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 36)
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
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                        toolbarBottomY = $0
                    }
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
            StudioView(name: context.podcast.author ?? "PodKnot Studio")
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
