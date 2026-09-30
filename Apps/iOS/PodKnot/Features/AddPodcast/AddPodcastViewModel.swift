import Foundation
import Observation
import PodKnotCore

@MainActor @Observable
final class AddPodcastViewModel {
    enum Destination: Hashable {
        case preview(Podcast, [PodcastCategory])
        case detail(FeedID)
    }

    var destination: Destination?
    var query = ""
    private(set) var rssPodcast: Podcast?
    private(set) var directoryOutcome: DirectorySearchOutcome?
    private(set) var feedFailure: LoadingFailure?
    private(set) var loading = false
    private(set) var loadingFeed = false

    private let directoryClient: PodcastDirectoryClient
    private let rssClient: RSSClient
    private var requestID = UUID()
    private var requestTask: Task<Void, Never>?
    private var selectedFeedURL: URL?
    private var selectedRSSResult = false
    private var selectedCategories: [PodcastCategory]?

    init(directoryClient: PodcastDirectoryClient, rssClient: RSSClient) {
        self.directoryClient = directoryClient
        self.rssClient = rssClient
    }

    var showsSearchResult: Bool {
        directoryOutcome != nil || rssPodcast != nil
    }

    var canRetryFeed: Bool {
        guard let feedFailure, selectedFeedURL != nil else { return false }
        if case .invalidInput = feedFailure { return false }
        return true
    }

    func cancelSearch() {
        requestTask?.cancel()
        requestTask = nil
        loading = false
        loadingFeed = false
    }

    func followed(_ feedID: FeedID) {
        destination = .detail(feedID)
    }

    func selectRSSResult(in libraryStore: LibraryStore) {
        guard let rssPodcast else { return }
        if let followed = libraryStore.podcast(url: rssPodcast.requestedURL)
            ?? libraryStore.podcast(url: rssPodcast.effectiveURL) {
            destination = .detail(followed.feedID)
        } else {
            destination = .preview(rssPodcast, [])
        }
    }

    /// Clearing the search field returns the screen to Discover.
    func queryChanged() {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              showsSearchResult || feedFailure != nil || loading
        else { return }
        cancelSearch()
        directoryOutcome = nil
        rssPodcast = nil
        feedFailure = nil
    }

    func changeSearch() {
        query = ""
        directoryOutcome = nil
    }

    func search(in libraryStore: LibraryStore) {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        rssPodcast = nil
        directoryOutcome = nil
        feedFailure = nil
        if input.contains("://") || input.lowercased().hasPrefix("www.") {
            guard let url = FeedURLNormalizer.normalize(input) else {
                cancelSearch()
                feedFailure = .invalidInput
                return
            }
            previewFeed(at: url, showRSSResult: true, in: libraryStore)
        } else {
            searchByName()
        }
    }

    func searchByName() {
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

    func previewFeed(
        at url: URL,
        showRSSResult: Bool = false,
        categories: [PodcastCategory]? = nil,
        in libraryStore: LibraryStore
    ) {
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
        selectedCategories = categories
        let client = rssClient

        let directoryCategories: [PodcastCategory]
        if let categories {
            directoryCategories = categories
        } else if !showRSSResult, case .success(let results) = directoryOutcome {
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

    func retryFeed(in libraryStore: LibraryStore) {
        if let selectedFeedURL {
            previewFeed(
                at: selectedFeedURL,
                showRSSResult: selectedRSSResult,
                categories: selectedCategories,
                in: libraryStore
            )
        }
    }

    func resultIdentifier(for podcast: DirectoryPodcast) -> String {
        let firstWord = podcast.title
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first
            .map(String.init) ?? "podcast"
        return "directory.result.\(firstWord)"
    }

    func discoverIdentifier(for section: DiscoverSection) -> String {
        switch section.kind {
        case .genre(let id): "discover.genre.\(id)"
        case .language(let code): "discover.language.\(code)"
        case .region(let code): "discover.region.\(code)"
        }
    }

    func directoryFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput: "Enter a podcast name to search."
        case .httpStatus(let status): "The directory returned HTTP \(status). Try again shortly."
        case .transport, .decoding: "Check your connection and try again."
        case .invalidFeed: "The directory returned an invalid response. Try again."
        }
    }

    func feedFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput: "Enter a valid HTTP or HTTPS RSS address."
        case .invalidFeed, .decoding: "This address does not contain a usable podcast feed."
        case .httpStatus(let status): "The feed returned HTTP \(status). Check the address and try again."
        case .transport: "Check your connection and try again."
        }
    }
}
