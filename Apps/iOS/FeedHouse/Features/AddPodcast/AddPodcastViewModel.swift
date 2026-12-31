import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class AddPodcastViewModel {
    enum Destination: Hashable {
        case preview(Podcast, [PodcastCategory])
        case detail(FeedID)
    }

    enum SourceState: Equatable {
        case loading
        case results([DirectoryPodcast])
        case noResults
        case failed(SourceFailure)
        /// The screen was left before the source answered.
        case interrupted

        var hasResults: Bool {
            if case .results = self { true } else { false }
        }

        var isUnanswered: Bool { self == .loading || self == .interrupted }
    }

    enum SourceFailure: Equatable {
        case unavailable
        case busy
        case signInNeeded

        init(_ error: any Error) {
            switch error as? GPodderError {
            case .authentication?: self = .signInNeeded
            case .rateLimited?, .retryAfter?, .server(503)?: self = .busy
            default: self = .unavailable
            }
        }
    }

    struct SourceSection: Equatable, Identifiable {
        let source: ProxySearchSource
        var state: SourceState
        var id: String { source.id }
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
    /// The directory is being asked; `loadingFeed` is a feed being previewed. Either can run without the other.
    private(set) var searching = false
    private(set) var loadingFeed = false
    private(set) var sourceSections: [SourceSection] = []
    /// The sources that failed on a pasted link none of the others had anything for.
    private(set) var failedLinkSources: [SourceSection] = []

    private let searchSources: (any PodcastSearchSources)?
    private var sourceTasks: [String: Task<Void, Never>] = [:]
    private var sourceQuery = ""
    /// Loads the pasted link itself, which waits for the sources that understand it; takes the sources not to ask
    /// again.
    private var loadLinkPage: ((Set<String>) -> Void)?
    private var sourceAccount: UUID?
    private var previewAccount: UUID?
    /// Why a pasted link isn't a feed, while some source has yet to answer about it.
    private var linkFailure: LoadingFailure?
    private var pastedLink: String?
    private let directoryClient: PodcastDirectoryClient
    private let rssClient: RSSClient
    private var searchID = UUID()
    private var searchTask: Task<Void, Never>?
    private var previewID = UUID()
    private var previewTask: Task<Void, Never>?
    private var selectedFeedURL: URL?
    private var selectedRSSResult = false
    private var selectedCategories: [PodcastCategory]?
    private let defaults: UserDefaults
    private let sourceTimeout: Duration

    init(
        directoryClient: PodcastDirectoryClient,
        rssClient: RSSClient,
        sources: (any PodcastSearchSources)? = nil,
        defaults: UserDefaults = .standard,
        sourceTimeout: Duration = .seconds(20)
    ) {
        self.sourceTimeout = sourceTimeout
        self.directoryClient = directoryClient
        self.rssClient = rssClient
        searchSources = sources
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.recentSearchesKey)
            .flatMap { try? JSONDecoder().decode([DirectoryPodcast].self, from: $0) } ?? []
        recentSearches = stored.compactMap(Self.storable)
        if recentSearches != stored { saveRecentSearches() }
    }

    var loading: Bool { searching || loadingFeed }

    var showsSearchResult: Bool {
        directoryOutcome != nil || rssPodcast != nil || showsLinkResults
    }

    /// Sources on their own: a pasted link that isn't a feed.
    var showsLinkResults: Bool {
        directoryOutcome == nil && !searching && !sourceSections.isEmpty && !(linkFailure != nil && loadingFeed)
    }

    /// Whether it is too early to say that nothing was found.
    var awaitsSources: Bool {
        sourceSections.contains { $0.state.isUnanswered } && !sourceSections.contains { $0.state.hasResults }
    }

    /// Changes when the account behind the sources does.
    var sourcesAccount: UUID? { searchSources?.searchAccount }

    var introText: String {
        let names = searchSources?.searchSources.map(\.name) ?? []
        guard !names.isEmpty else { return "Search by name. RSS links work too." }
        return "Search by name. \((["RSS"] + names).formatted(.list(type: .and))) links work too."
    }

    var searchPrompt: String {
        searchSources?.searchSources.isEmpty == false ? "Podcast name or link" : "Podcast name or feed link"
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
        guard let podcast = Self.storable(podcast) else { return }
        recentSearches.removeAll { $0.feedURL == podcast.feedURL }
        recentSearches.insert(podcast, at: 0)
        recentSearches = Array(recentSearches.prefix(Self.recentSearchLimit))
        saveRecentSearches()
    }

    private func saveRecentSearches() {
        if let data = try? JSONEncoder().encode(recentSearches) {
            defaults.set(data, forKey: Self.recentSearchesKey)
        }
    }

    /// An address with the proxy account's token is never stored.
    private static func storable(_ podcast: DirectoryPodcast) -> DirectoryPodcast? {
        guard !ProxiedFeedURL.carriesToken(podcast.feedURL) else { return nil }
        guard let artwork = podcast.artworkURL, ProxiedFeedURL.carriesToken(artwork) else { return podcast }
        return DirectoryPodcast(
            title: podcast.title, author: podcast.author, feedURL: podcast.feedURL,
            latestReleaseDate: podcast.latestReleaseDate, categories: podcast.categories
        )
    }

    /// Pushing a podcast keeps everything running for the way back.
    func viewDisappeared() {
        if destination == nil { cancelSearch() }
    }

    func cancelSearch() {
        // The sources' answers stay, so the directory's missing one has to be said.
        if searching, !sourceSections.isEmpty {
            directoryOutcome = .failure(.transport(.cancelled))
        }
        cancelDirectorySearch()
        previewTask?.cancel()
        loadingFeed = false
        sourceTasks.values.forEach { $0.cancel() }
        sourceTasks = [:]
        for index in sourceSections.indices where sourceSections[index].state == .loading {
            sourceSections[index].state = .interrupted
        }
    }

    private func cancelDirectorySearch() {
        searchTask?.cancel()
        searching = false
    }

    private func resetSources() {
        sourceTasks.values.forEach { $0.cancel() }
        sourceTasks = [:]
        sourceSections = []
        failedLinkSources = []
        linkFailure = nil
        loadLinkPage = nil
    }

    /// What one account's sources said, or are being asked, means nothing to another.
    func accountChanged() {
        // A preview's address carries the token of the account it was found with.
        if case .preview(let podcast, _) = destination, previewAccount != sourcesAccount,
           ProxiedFeedURL.carriesToken(podcast.requestedURL) || ProxiedFeedURL.carriesToken(podcast.effectiveURL) {
            destination = nil
        }
        guard !sourceSections.isEmpty || !failedLinkSources.isEmpty, sourcesAccount != sourceAccount else { return }
        let failure = linkFailure
        let loadPage = loadLinkPage
        resetSources()
        if let loadPage {
            if loadingFeed { loadPage([]) }
        } else if let failure {
            loadingFeed = false
            feedFailure = failure
        }
    }

    /// Asks every matching source on its own, so none of them waits for another. False when there is none to ask.
    private func askSources(_ text: String, where matches: (ProxySearchSource) -> Bool = { _ in true }) -> Bool {
        guard let searchSources else { return false }
        let sources = searchSources.searchSources.filter(matches)
        guard !sources.isEmpty else { return false }
        sourceQuery = text
        sourceAccount = searchSources.searchAccount
        sourceSections = sources.map { SourceSection(source: $0, state: .loading) }
        sources.forEach(ask)
        return true
    }

    private func ask(_ source: ProxySearchSource) {
        guard let searchSources else { return }
        let text = sourceQuery
        let timeout = sourceTimeout
        sourceTasks[source.id] = Task {
            let search = Task { try await searchSources.search(source: source.id, query: text) }
            // Requests wait a minute by default; a pasted link has nothing else to show meanwhile.
            let limit = Task {
                try await Task.sleep(for: timeout)
                search.cancel()
            }
            defer { limit.cancel() }
            let state: SourceState
            do {
                let results = try await withTaskCancellationHandler {
                    try await search.value
                } onCancel: {
                    search.cancel()
                }
                state = results.isEmpty ? .noResults : .results(results)
            } catch {
                state = .failed(SourceFailure(error))
            }
            guard !Task.isCancelled else { return }
            sourceAnswered(source.id, state)
        }
    }

    func retrySource(_ id: String) {
        accountChanged()
        guard let index = sourceSections.firstIndex(where: { $0.id == id }) else { return }
        switch sourceSections[index].state {
        case .failed, .interrupted:
            sourceSections[index].state = .loading
            ask(sourceSections[index].source)
        case .loading, .results, .noResults:
            break
        }
    }

    private func sourceAnswered(_ id: String, _ state: SourceState) {
        guard sourcesAccount == sourceAccount else {
            accountChanged()
            return
        }
        guard let index = sourceSections.firstIndex(where: { $0.id == id }) else { return }
        sourceSections[index].state = state
        guard let failure = linkFailure else { return }
        if state.hasResults {
            linkFailure = nil
            loadingFeed = false
        } else if !sourceSections.contains(where: { $0.state.isUnanswered || $0.state.hasResults }) {
            let failed = sourceSections.filter { $0.state != .noResults }
            let asked = Set(sourceSections.map(\.id))
            let loadPage = loadLinkPage
            resetSources()
            if failed.isEmpty, let loadPage { return loadPage(asked) }
            loadingFeed = false
            // A page that didn't load is the link's own trouble, whatever the sources did.
            switch failure {
            case .transport, .httpStatus:
                feedFailure = failure
            case .invalidInput, .invalidFeed, .decoding:
                if failed.isEmpty {
                    feedFailure = failure
                } else {
                    failedLinkSources = failed
                }
            }
        }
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
            previewAccount = sourcesAccount
            destination = .preview(rssPodcast, [])
        }
    }

    /// Clearing the search field returns the screen to Discover.
    func queryChanged() {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              showsSearchResult || feedFailure != nil || loading
                || !sourceSections.isEmpty || !failedLinkSources.isEmpty
        else { return }
        cancelSearch()
        resetSources()
        directoryOutcome = nil
        rssPodcast = nil
        feedFailure = nil
    }

    func changeSearch() {
        resetSources()
        query = ""
        directoryOutcome = nil
    }

    func search(in libraryStore: LibraryStore) {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        resetSources()
        rssPodcast = nil
        directoryOutcome = nil
        feedFailure = nil
        if input.contains("://") || input.lowercased().hasPrefix("www.") {
            pastedLink = input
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
        cancelDirectorySearch()
        previewTask?.cancel()
        resetSources()
        let id = UUID()
        searchID = id
        searching = true
        directoryOutcome = nil
        feedFailure = nil
        loadingFeed = false
        let client = directoryClient
        _ = askSources(submittedQuery)

        searchTask = Task {
            do {
                let outcome = try await client.search(query: submittedQuery)
                guard searchID == id, !Task.isCancelled else { return }
                directoryOutcome = outcome
                searching = false
            } catch is CancellationError {
                return
            } catch {
                guard searchID == id, !Task.isCancelled else { return }
                directoryOutcome = .failure(.transport(.unknown))
                searching = false
            }
        }
    }

    func previewFeed(
        at url: URL,
        showRSSResult: Bool = false,
        categories: [PodcastCategory]? = nil,
        in libraryStore: LibraryStore,
        asked: Set<String> = []
    ) {
        previewTask?.cancel()
        // Opening a result leaves the searches to finish; a link starts over.
        if showRSSResult {
            cancelDirectorySearch()
            resetSources()
        }
        let id = UUID()
        previewID = id
        feedFailure = nil
        selectedRSSResult = showRSSResult
        if !showRSSResult, let followed = libraryStore.podcast(url: url) {
            loadingFeed = false
            destination = .detail(followed.feedID)
            return
        }
        loadingFeed = true
        selectedFeedURL = url
        selectedCategories = categories
        // A link a source understands is most likely a page, not worth loading before that source is asked.
        if showRSSResult, askSources(
            pastedLink ?? url.absoluteString, where: { !asked.contains($0.id) && $0.understands(url) }
        ) {
            linkFailure = .invalidFeed
            loadLinkPage = { [weak self] asked in
                self?.previewFeed(
                    at: url, showRSSResult: true, categories: categories, in: libraryStore, asked: asked
                )
            }
            return
        }
        let client = rssClient
        let account = sourcesAccount

        let directoryCategories: [PodcastCategory]
        if let categories {
            directoryCategories = categories
        } else if !showRSSResult, case .success(let results) = directoryOutcome {
            directoryCategories = results.first { $0.feedURL == url }?.categories ?? []
        } else {
            directoryCategories = []
        }

        previewTask = Task {
            do {
                let outcome = try await client.preview(url: url)
                guard previewID == id, !Task.isCancelled else { return }
                loadingFeed = false
                switch outcome {
                case .success(let podcast):
                    if showRSSResult {
                        rssPodcast = podcast
                    } else if let followed = libraryStore.podcast(url: podcast.requestedURL)
                        ?? libraryStore.podcast(url: podcast.effectiveURL) {
                        destination = .detail(followed.feedID)
                    } else {
                        previewAccount = account
                        destination = .preview(podcast, directoryCategories)
                        accountChanged()
                    }
                case .failure(let failure):
                    // Not a feed, but possibly a page one of the sources knows.
                    if showRSSResult, failure != .invalidInput, askSources(
                        pastedLink ?? url.absoluteString, where: { !asked.contains($0.id) }
                    ) {
                        linkFailure = failure
                        loadingFeed = true
                    } else {
                        feedFailure = failure
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard previewID == id, !Task.isCancelled else { return }
                loadingFeed = false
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

    func resultIdentifier(for podcast: DirectoryPodcast, source: ProxySearchSource) -> String {
        "source.\(source.id)." + resultIdentifier(for: podcast).dropFirst("directory.".count)
    }

    func sourceMessage(for section: SourceSection) -> String? {
        let name = section.source.name
        return switch section.state {
        case .failed(.unavailable): "\(name) isn’t available right now."
        case .failed(.busy): "\(name) is busy. Try again in a moment."
        case .failed(.signInNeeded): "Sign in to your server again in Settings to search \(name)."
        case .interrupted: "The search of \(name) was interrupted."
        case .loading, .results, .noResults: nil
        }
    }

    func canRetrySource(_ section: SourceSection) -> Bool {
        switch section.state {
        case .failed(.unavailable), .failed(.busy), .interrupted: true
        case .failed(.signInNeeded), .loading, .results, .noResults: false
        }
    }

    var failedLinkMessage: String {
        failedLinkSources.compactMap(sourceMessage(for:)).joined(separator: "\n")
    }

    var canRetryFailedLink: Bool {
        failedLinkSources.contains(where: canRetrySource)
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
