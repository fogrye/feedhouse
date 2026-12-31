import FeedHouseCore
import SwiftUI

struct AddPodcastView: View {

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(DiscoverDirectory.self) private var discoverDirectory

    private let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var viewModel: AddPodcastViewModel
    @State private var isSearchPresented = false

    init(
        clients: DiscoveryClients,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        _viewModel = State(initialValue: AddPodcastViewModel(
            directoryClient: clients.directory, rssClient: clients.rss, sources: clients.sources
        ))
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
            .onDisappear { viewModel.viewDisappeared() }
            // The account can change while another tab is showing.
            .onAppear { viewModel.accountChanged() }
            .onChange(of: viewModel.sourcesAccount) { viewModel.accountChanged() }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(viewModel.introText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                if viewModel.loadingFeed, viewModel.showsSearchResult || viewModel.searching {
                    loadingStatusCard
                } else if let directoryOutcome = viewModel.directoryOutcome {
                    directoryContent(for: directoryOutcome)
                    sourceContent(viewModel.sourceSections)
                } else if let rssPodcast = viewModel.rssPodcast {
                    sectionTitle("Podcast from RSS Feed")
                    Button {
                        viewModel.selectRSSResult(in: libraryStore)
                    } label: {
                        podcastResultLabel(
                            title: rssPodcast.title,
                            subtitle: viewModel.subtitle(
                                author: rssPodcast.author, feedURL: rssPodcast.requestedURL, in: libraryStore
                            ),
                            artworkURL: rssPodcast.artworkURL
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("rss.result")
                } else if viewModel.searching {
                    loadingStatusCard
                    if let feedFailure = viewModel.feedFailure {
                        feedFailureCard(feedFailure)
                            .padding(.top, 16)
                    }
                    // Only answers: the card above already says a search is running.
                    sourceContent(viewModel.sourceSections.filter { $0.state != .loading })
                } else if viewModel.showsLinkResults {
                    if let feedFailure = viewModel.feedFailure {
                        feedFailureCard(feedFailure)
                    }
                    sourceContent(viewModel.sourceSections)
                } else if viewModel.loadingFeed {
                    loadingStatusCard
                } else if let feedFailure = viewModel.feedFailure {
                    feedFailureCard(feedFailure)
                } else if !viewModel.failedLinkSources.isEmpty {
                    statusCard(
                        title: "Couldn’t Load Link",
                        systemImage: "exclamationmark.triangle",
                        message: viewModel.failedLinkMessage,
                        action: viewModel.canRetryFailedLink
                            ? ("Try Again", { viewModel.retryFeed(in: libraryStore) })
                            : nil
                    )
                } else if !isSearchPresented {
                    // A focused, empty field leaves the screen to the keyboard.
                    recentSearchesContent
                    discoverContent
                }
            }
            .padding(.bottom, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(
            text: $viewModel.query,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text(viewModel.searchPrompt)
        )
        .textInputAutocapitalization(.never)
        .submitLabel(.search)
        .onSubmit(of: .search) { viewModel.search(in: libraryStore) }
        .onChange(of: viewModel.query) { viewModel.queryChanged() }
        .task(id: libraryStore.podcasts) {
            await discoverDirectory.load(library: libraryStore.podcasts)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.body)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 8)
    }

    @ViewBuilder
    private var recentSearchesContent: some View {
        if !viewModel.recentSearches.isEmpty {
            sectionTitle("Recently Searched")
            podcastList(viewModel.recentSearches, identifier: { "recent.\(viewModel.resultIdentifier(for: $0))" })
        }
    }

    @ViewBuilder
    private var discoverContent: some View {
        switch discoverDirectory.state {
        case .loading where discoverDirectory.sections.isEmpty:
            HStack(spacing: 12) {
                ProgressView()
                Text("Finding popular shows")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .accessibilityElement(children: .combine)
        case .failed where discoverDirectory.sections.isEmpty,
             .loaded where discoverDirectory.sections.isEmpty:
            if viewModel.recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("What would you like to hear?")
                        .font(.title2)
                        .accessibilityAddTraits(.isHeader)
                    Text("Find a favorite show, or bring one in with its RSS feed link.")
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.top, 24)
            }
        default:
            ForEach(discoverDirectory.sections) { section in
                sectionTitle(section.title)
                ScrollView(.horizontal) {
                    // Eager, so the shelf is as tall as its tallest card (two-line title plus publisher).
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(section.podcasts, id: \.feedURL) { podcast in
                            discoverCard(podcast)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier(viewModel.discoverIdentifier(for: section))
            }
        }
    }

    private func discoverCard(_ podcast: DirectoryPodcast) -> some View {
        Button {
            viewModel.previewFeed(at: podcast.feedURL, categories: podcast.categories, in: libraryStore)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkView(url: podcast.artworkURL, size: 140, accessibilityLabel: "Artwork for \(podcast.title)")
                VStack(alignment: .leading, spacing: 2) {
                    // Up to two lines; a longer title fades out instead of ending in an ellipsis.
                    FadingMultilineText(title: podcast.title, textStyle: .subheadline)
                    if let author = podcast.author {
                        ViewThatFits(in: .horizontal) {
                            Text(author)
                            Text(author)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .mask {
                                    LinearGradient(
                                        stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                }
                                .clipped()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 140, alignment: .leading)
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
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.loadingFeed ? "Checking RSS Feed…" : "Searching Podcasts…")
                        .font(.headline)
                    Text(viewModel.loadingFeed
                        ? "Loading the podcast from this link."
                        : "Looking for shows that match your search.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func directoryContent(for outcome: DirectorySearchOutcome) -> some View {
        switch outcome {
        case .success(let podcasts):
            sectionTitle("Podcasts")
            podcastList(podcasts, identifier: viewModel.resultIdentifier(for:))
        case .noResults:
            if !viewModel.awaitsSources {
                statusCard(
                    title: "No Podcasts Found",
                    systemImage: "magnifyingglass",
                    message: "Try a different search.",
                    action: ("Change Search", {
                        viewModel.changeSearch()
                        isSearchPresented = true
                    })
                )
            }
        case .failure(let failure):
            statusCard(
                title: "Couldn’t Search Podcasts",
                systemImage: "exclamationmark.triangle",
                message: viewModel.directoryFailureDescription(for: failure),
                action: ("Try Again", { viewModel.searchByName() })
            )
        }
        if let feedFailure = viewModel.feedFailure {
            feedFailureCard(feedFailure)
                .padding(.top, 16)
        }
    }

    private func sourceContent(_ sections: [AddPodcastViewModel.SourceSection]) -> some View {
        ForEach(sections) { section in
            if section.state != .noResults {
                sectionTitle(section.source.name)
                    .accessibilityIdentifier("search.source.\(section.id)")
            }
            switch section.state {
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 20)
                    .accessibilityLabel("Searching \(section.source.name)")
            case .results(let podcasts):
                podcastList(podcasts, identifier: { viewModel.resultIdentifier(for: $0, source: section.source) })
            case .failed, .interrupted:
                sourceProblem(section)
            case .noResults:
                EmptyView()
            }
        }
    }

    private func sourceProblem(_ section: AddPodcastViewModel.SourceSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = viewModel.sourceMessage(for: section) {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if viewModel.canRetrySource(section) {
                Button("Try Again") { viewModel.retrySource(section.id) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("search.source.\(section.id).retry")
            }
        }
        .padding(.horizontal, 20)
    }

    private func podcastList(
        _ podcasts: [DirectoryPodcast],
        identifier: @escaping (DirectoryPodcast) -> String
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(podcasts.enumerated()), id: \.element.feedURL) { index, podcast in
                directoryResultRow(podcast, identifier: identifier(podcast))
                if index < podcasts.count - 1 {
                    Divider().padding(.leading, 88).padding(.trailing, 20)
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func directoryResultRow(_ podcast: DirectoryPodcast, identifier: String) -> some View {
        Button {
            viewModel.openSearchResult(podcast, in: libraryStore)
        } label: {
            podcastResultLabel(
                title: podcast.title,
                subtitle: viewModel.subtitle(author: podcast.author, feedURL: podcast.feedURL, in: libraryStore),
                artworkURL: podcast.artworkURL
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Previews this podcast before following.")
    }

    private func podcastResultLabel(title: String, subtitle: String?, artworkURL: URL?) -> some View {
        HStack(spacing: 8) {
            PodcastRow(
                title: title,
                subtitle: subtitle,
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
        statusCard(
            title: viewModel.feedFailureTitle(for: failure),
            systemImage: "exclamationmark.triangle",
            message: viewModel.feedFailureDescription(for: failure),
            action: viewModel.canRetryFeed ? ("Try Again", { viewModel.retryFeed(in: libraryStore) }) : nil
        )
    }

    private func statusCard(
        title: String,
        systemImage: String,
        message: String,
        action: (title: String, perform: () -> Void)?
    ) -> some View {
        AddPodcastCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.title3.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                if let action {
                    Button(action.title, action: action.perform)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.horizontal, 16)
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
