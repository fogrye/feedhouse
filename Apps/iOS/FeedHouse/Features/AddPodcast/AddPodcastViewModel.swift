import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class AddPodcastViewModel {
    enum Destination: Hashable {
        case preview(Podcast, [PodcastCategory])
        case detail(FeedID)
    }

    static let recentSearchesKey = "addPodcast.recentSearches"
    static let recentSearchLimit = 5

    var destination: Destination?
    var query = ""
    /// Podcasts opened from search results, newest first.
    private(set) var recentSearches: [DirectoryPodcast]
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
    private let defaults: UserDefaults

    init(directoryClient: PodcastDirectoryClient, rssClient: RSSClient, defaults: UserDefaults = .standard) {
        self.directoryClient = directoryClient
        self.rssClient = rssClient
        self.defaults = defaults
        recentSearches = defaults.data(forKey: Self.recentSearchesKey)
            .flatMap { try? JSONDecoder().decode([DirectoryPodcast].self, from: $0) } ?? []
    }

    var showsSearchResult: Bool {
        directoryOutcome != nil || rssPodcast != nil
    }

    var canRetryFeed: Bool {
        guard let feedFailure, selectedFeedURL != nil else { return false }
        switch feedFailure {
        case .invalidInput, .invalidFeed, .decoding: return false
        case .transport, .httpStatus: return true
        }
    }

    func subtitle(author: String?, feedURL: URL, in libraryStore: LibraryStore) -> String? {
        let following = libraryStore.podcast(url: feedURL) != nil ? "Following" : nil
        let parts = [author, following].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func openSearchResult(_ podcast: DirectoryPodcast, in libraryStore: LibraryStore) {
        remember(podcast)
        previewFeed(at: podcast.feedURL, categories: podcast.categories, in: libraryStore)
    }

    private func remember(_ podcast: DirectoryPodcast) {
        recentSearches.removeAll { $0.feedURL == podcast.feedURL }
        recentSearches.insert(podcast, at: 0)
        recentSearches = Array(recentSearches.prefix(Self.recentSearchLimit))
        if let data = try? JSONEncoder().encode(recentSearches) {
            defaults.set(data, forKey: Self.recentSearchesKey)
        }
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
        remember(DirectoryPodcast(
            title: rssPodcast.title, author: rssPodcast.author,
            artworkURL: rssPodcast.artworkURL, feedURL: rssPodcast.requestedURL
        ))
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
        case .transport, .decoding: "Search isn’t available right now. Check your connection and try again."
        case .invalidFeed: "The directory returned an invalid response. Try again."
        }
    }

    func feedFailureTitle(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput, .invalidFeed, .decoding: "Not a Podcast Feed"
        case .httpStatus, .transport: "Couldn’t Load Feed"
        }
    }

    func feedFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput: "Enter a valid HTTP or HTTPS RSS address."
        case .invalidFeed, .decoding: "This link doesn’t lead to a podcast. Paste the show’s RSS feed link instead."
        case .httpStatus(let status): "The feed returned HTTP \(status). Check the address and try again."
        case .transport: "The feed didn’t respond. Check your connection and try again."
        }
    }
}
