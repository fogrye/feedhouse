import PodKnotCore
import SwiftUI

struct AddPodcastView: View {

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(DiscoverDirectory.self) private var discoverDirectory

    private let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var viewModel: AddPodcastViewModel

    init(
        clients: DiscoveryClients,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        _viewModel = State(initialValue: AddPodcastViewModel(directoryClient: clients.directory, rssClient: clients.rss))
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    var body: some View {
        content
            .navigationTitle("Find Podcasts")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $viewModel.destination) { destination in
                switch destination {
                case .preview(let podcast, let categories):
                    PodcastDetailView(
                        podcast: podcast,
                        previewCategories: categories,
                        onFollow: { feedID in viewModel.followed(feedID) },
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                case .detail(let feedID):
                    PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
                }
            }
            .onDisappear { viewModel.cancelSearch() }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("Search by name. RSS links work too.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if viewModel.loading, viewModel.showsSearchResult {
                    loadingStatusCard
                } else if let directoryOutcome = viewModel.directoryOutcome {
                    directoryContent(for: directoryOutcome)
                } else if let rssPodcast = viewModel.rssPodcast {
                    Text("Podcast from RSS feed")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        viewModel.selectRSSResult(in: libraryStore)
                    } label: {
                        podcastResultLabel(
                            title: rssPodcast.title,
                            author: rssPodcast.author,
                            artworkURL: rssPodcast.artworkURL
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, -20)
                    .accessibilityIdentifier("rss.result")
                } else {
                    // Discover stays below pending and failed requests so it is never lost.
                    if viewModel.loading {
                        loadingStatusCard
                    } else if let feedFailure = viewModel.feedFailure {
                        feedFailureCard(feedFailure)
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            Text("What do you want to listen to?")
                                .font(.largeTitle.weight(.bold))
                                .accessibilityAddTraits(.isHeader)
                            Text("Find a favorite show, or bring a podcast with its RSS feed link.")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, discoverDirectory.sections.isEmpty ? 64 : 24)
                    }
                    discoverContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(
            text: $viewModel.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Podcast name or feed link"
        )
        .textInputAutocapitalization(.never)
        .submitLabel(.search)
        .onSubmit(of: .search) { viewModel.search(in: libraryStore) }
        .onChange(of: viewModel.query) { viewModel.queryChanged() }
        .task(id: libraryStore.snapshot.podcasts) {
            await discoverDirectory.load(library: libraryStore.snapshot.podcasts)
        }
    }

    @ViewBuilder
    private var discoverContent: some View {
        if discoverDirectory.sections.isEmpty, discoverDirectory.state == .loading {
            HStack(spacing: 12) {
                ProgressView()
                Text("Finding popular shows")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
        }
        ForEach(discoverDirectory.sections) { section in
            VStack(alignment: .leading, spacing: 12) {
                Text(section.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(section.podcasts, id: \.feedURL) { podcast in
                            discoverCard(podcast)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
                .accessibilityIdentifier(viewModel.discoverIdentifier(for: section))
            }
            .padding(.top, 8)
        }
    }

    private func discoverCard(_ podcast: DirectoryPodcast) -> some View {
        Button {
            viewModel.previewFeed(at: podcast.feedURL, categories: podcast.categories, in: libraryStore)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(url: podcast.artworkURL, size: 132, accessibilityLabel: "Artwork for \(podcast.title)")
                Text(podcast.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true)
                if let author = podcast.author {
                    Text(author)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 132, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Previews this podcast before following.")
        .accessibilityAddTraits(.isButton)
    }

    private var loadingStatusCard: some View {
        AddPodcastCard {
            HStack(alignment: .center, spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.loadingFeed ? "Loading Feed" : "Searching Podcasts")
                        .font(.headline)
                    Text(viewModel.loadingFeed ? "Loading podcast from RSS feed." : "Looking for matching podcasts.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func directoryContent(for outcome: DirectorySearchOutcome) -> some View {
        switch outcome {
        case .success(let podcasts):
            Text("Podcasts")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(podcasts.enumerated()), id: \.element.feedURL) { index, podcast in
                    directoryResultRow(podcast)
                    if index < podcasts.count - 1 {
                        Divider().padding(.leading, 96)
                    }
                }
            }
            .padding(.horizontal, -20)
            .background(Color(uiColor: .secondarySystemGroupedBackground))

            if let feedFailure = viewModel.feedFailure {
                feedFailureCard(feedFailure)
            }
        case .noResults:
            AddPodcastCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("No Podcasts Found", systemImage: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                    Text("Try a different search.")
                        .foregroundStyle(.secondary)
                    Button("Change Search") {
                        viewModel.changeSearch()
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .failure(let failure):
            AddPodcastCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Couldn’t Search Podcasts", systemImage: "wifi.exclamationmark")
                        .font(.title3.weight(.semibold))
                    Text(viewModel.directoryFailureDescription(for: failure))
                        .foregroundStyle(.secondary)
                    Button("Try Again") { viewModel.searchByName() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func directoryResultRow(_ podcast: DirectoryPodcast) -> some View {
        Button {
            viewModel.previewFeed(at: podcast.feedURL, in: libraryStore)
        } label: {
            podcastResultLabel(
                title: podcast.title,
                author: podcast.author,
                artworkURL: podcast.artworkURL
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(viewModel.resultIdentifier(for: podcast))
        .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Previews this podcast before following.")
    }

    private func podcastResultLabel(title: String, author: String?, artworkURL: URL?) -> some View {
        HStack(spacing: 8) {
            PodcastRow(
                title: title,
                subtitle: author,
                artworkURL: artworkURL,
                newEpisodeCount: 0
            )
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .contentShape(Rectangle())
    }


    private func feedFailureCard(_ failure: LoadingFailure) -> some View {
        AddPodcastCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Couldn’t Load Feed", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(viewModel.feedFailureDescription(for: failure))
                    .foregroundStyle(.secondary)
                if viewModel.canRetryFeed {
                    Button("Try Again") { viewModel.retryFeed(in: libraryStore) }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

#if DEBUG
#Preview("Find Podcasts") {
    PreviewHost { context in
        NavigationStack {
            AddPodcastView(clients: context.discoveryClients)
        }
    }
}
#endif

