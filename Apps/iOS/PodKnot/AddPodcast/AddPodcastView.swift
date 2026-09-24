import PodKnotCore
import SwiftUI

struct AddPodcastView: View {

    private enum Destination: Hashable {
        case preview(Podcast, [PodcastCategory])
        case detail(FeedID)
    }

    @Environment(LibraryStore.self) private var libraryStore

    private let directoryClient: PodcastDirectoryClient
    private let rssClient: RSSClient
    private let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var destination: Destination?
    @State private var query = ""
    @State private var rssPodcast: Podcast?
    @State private var selectedRSSResult = false
    @State private var directoryOutcome: DirectorySearchOutcome?
    @State private var feedFailure: LoadingFailure?
    @State private var loading = false
    @State private var requestID = UUID()
    @State private var requestTask: Task<Void, Never>?
    @State private var selectedFeedURL: URL?
    @State private var loadingFeed = false

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
#if DEBUG
        if let scenario = UITestFixtureCatalog.currentScenario {
            directoryClient = UITestFixtureCatalog.directoryClient(for: scenario)
            rssClient = UITestFixtureCatalog.rssClient(for: scenario)
        } else {
            directoryClient = PodcastDirectoryClient()
            rssClient = RSSClient()
        }
#else
        directoryClient = PodcastDirectoryClient()
        rssClient = RSSClient()
#endif
    }

    var body: some View {
        content
            .navigationTitle("Find Podcasts")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case .preview(let podcast, let categories):
                    PodcastDetailView(
                        podcast: podcast,
                        previewCategories: categories,
                        onFollow: { feedID in self.destination = .detail(feedID) },
                        onPlaybackDockScroll: onPlaybackDockScroll
                    )
                case .detail(let feedID):
                    PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
                }
            }
            .onDisappear {
                requestTask?.cancel()
            }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("Search by name. RSS links work too.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if loading {
                    loadingStatusCard
                } else if let directoryOutcome {
                    directoryContent(for: directoryOutcome)
                } else if let rssPodcast {
                    Text("Podcast from RSS feed")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        if let followed = libraryStore.podcast(url: rssPodcast.requestedURL)
                            ?? libraryStore.podcast(url: rssPodcast.effectiveURL) {
                            destination = .detail(followed.feedID)
                        } else {
                            destination = .preview(rssPodcast, [])
                        }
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
                } else if let feedFailure {
                    feedFailureCard(feedFailure)
                } else {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("What do you want to listen to?")
                            .font(.largeTitle.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Find a favorite show, or bring a podcast with its RSS feed link.")
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 64)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Podcast name or feed link"
        )
        .textInputAutocapitalization(.never)
        .submitLabel(.search)
        .onSubmit(of: .search, search)
    }

    private var loadingStatusCard: some View {
        AddPodcastCard {
            HStack(alignment: .center, spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 4) {
                    Text(loadingFeed ? "Loading Feed" : "Searching Podcasts")
                        .font(.headline)
                    Text(loadingFeed ? "Loading podcast from RSS feed." : "Looking for matching podcasts.")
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

            if let feedFailure {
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
                        query = ""
                        directoryOutcome = nil
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .failure(let failure):
            AddPodcastCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Couldn’t Search Podcasts", systemImage: "wifi.exclamationmark")
                        .font(.title3.weight(.semibold))
                    Text(directoryFailureDescription(for: failure))
                        .foregroundStyle(.secondary)
                    Button("Try Again", action: searchByName)
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func directoryResultRow(_ podcast: DirectoryPodcast) -> some View {
        Button {
            previewFeed(at: podcast.feedURL)
        } label: {
            podcastResultLabel(
                title: podcast.title,
                author: podcast.author,
                artworkURL: podcast.artworkURL
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(resultIdentifier(for: podcast))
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

    private var canRetryFeed: Bool {
        guard let feedFailure = feedFailure, selectedFeedURL != nil else { return false }
        if case .invalidInput = feedFailure {
            return false
        }
        return true
    }
    private func search() {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        rssPodcast = nil
        directoryOutcome = nil
        feedFailure = nil
        if input.contains("://") || input.lowercased().hasPrefix("www.") {
            guard let url = FeedURLNormalizer.normalize(input) else {
                feedFailure = .invalidInput
                return
            }
            previewFeed(at: url, showRSSResult: true)
        } else {
            searchByName()
        }
    }
    private func searchByName() {
        let submittedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submittedQuery.isEmpty else {
            directoryOutcome = .failure(.invalidInput)
            return
        }
        requestTask?.cancel()
        let id = UUID()
        requestID = id
        loading = true
        directoryOutcome = nil
        feedFailure = nil
        loadingFeed = false
        let client = directoryClient

        requestTask = Task {
            do {
                let outcome = try await client.search(query: submittedQuery)
                guard requestID == id, !Task.isCancelled else { return }
                directoryOutcome = outcome
                loading = false
            } catch is CancellationError {
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                directoryOutcome = .failure(.transport(.unknown))
                loading = false
            }
        }
    }


    private func previewFeed(at url: URL, showRSSResult: Bool = false) {
        requestTask?.cancel()
        let id = UUID()
        requestID = id
        feedFailure = nil
        selectedRSSResult = showRSSResult
        if !showRSSResult, let followed = libraryStore.podcast(url: url) {
            loading = false
            loadingFeed = false
            destination = .detail(followed.feedID)
            return
        }
        loading = true
        loadingFeed = true
        selectedFeedURL = url
        let client = rssClient

        let directoryCategories: [PodcastCategory]
        if !showRSSResult, case .success(let results) = directoryOutcome {
            directoryCategories = results.first { $0.feedURL == url }?.categories ?? []
        } else {
            directoryCategories = []
        }

        requestTask = Task {
            do {
                let outcome = try await client.preview(url: url)
                guard requestID == id, !Task.isCancelled else { return }
                loading = false
                switch outcome {
                case .success(let podcast):
                    if showRSSResult {
                        rssPodcast = podcast
                    } else if let followed = libraryStore.podcast(url: podcast.requestedURL)
                        ?? libraryStore.podcast(url: podcast.effectiveURL) {
                        destination = .detail(followed.feedID)
                    } else {
                        destination = .preview(podcast, directoryCategories)
                    }
                case .failure(let failure):
                    feedFailure = failure
                }
            } catch is CancellationError {
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                loading = false
                feedFailure = .transport(.unknown)
            }
        }
    }

    private func retryFeed() {
        if let selectedFeedURL {
            previewFeed(at: selectedFeedURL, showRSSResult: selectedRSSResult)
        }
    }

    private func resultIdentifier(for podcast: DirectoryPodcast) -> String {
        let firstWord = podcast.title
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first
            .map(String.init) ?? "podcast"
        return "directory.result.\(firstWord)"
    }

    private func directoryFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput:
            "Enter a podcast name to search."
        case .httpStatus(let status):
            "The directory returned HTTP \(status). Try again shortly."
        case .transport, .decoding:
            "Check your connection and try again."
        case .invalidFeed:
            "The directory returned an invalid response. Try again."
        }
    }

    private func feedFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput:
            "Enter a valid HTTP or HTTPS RSS address."
        case .invalidFeed, .decoding:
            "This address does not contain a usable podcast feed."
        case .httpStatus(let status):
            "The feed returned HTTP \(status). Check the address and try again."
        case .transport:
            "Check your connection and try again."
        }
    }

    private func feedFailureCard(_ failure: LoadingFailure) -> some View {
        AddPodcastCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Couldn’t Load Feed", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(feedFailureDescription(for: failure))
                    .foregroundStyle(.secondary)
                if canRetryFeed {
                    Button("Try Again", action: retryFeed)
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

