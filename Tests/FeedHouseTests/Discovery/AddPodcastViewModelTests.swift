import XCTest
@testable import FeedHouse
import FeedHouseCore

final class AddPodcastViewModelTests: XCTestCase {
    @MainActor
    func testCancellingDirectorySearchLeavesLoadingState() {
        let model = AddPodcastViewModel(directoryClient: PodcastDirectoryClient(), rssClient: RSSClient())
        model.query = "Atlas"
        model.searchByName()
        XCTAssertTrue(model.loading)

        model.cancelSearch()

        XCTAssertFalse(model.loading)
        XCTAssertFalse(model.loadingFeed)
        XCTAssertNil(model.directoryOutcome)
        XCTAssertEqual(model.query, "Atlas")
    }

    @MainActor
    func testCancellingRSSPreviewLeavesLoadingState() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let model = AddPodcastViewModel(directoryClient: PodcastDirectoryClient(), rssClient: RSSClient())
        let url = try XCTUnwrap(URL(string: "https://example.com/feed.xml"))
        model.previewFeed(at: url, showRSSResult: true, in: library)
        XCTAssertTrue(model.loading)
        XCTAssertTrue(model.loadingFeed)

        model.cancelSearch()

        XCTAssertFalse(model.loading)
        XCTAssertFalse(model.loadingFeed)
        XCTAssertNil(model.feedFailure)
        XCTAssertNil(model.destination)
    }

    @MainActor
    func testInvalidRSSSubmissionReplacesPendingDirectorySearch() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let model = AddPodcastViewModel(directoryClient: PodcastDirectoryClient(), rssClient: RSSClient())
        defer { model.cancelSearch() }
        model.query = "Atlas"
        model.search(in: library)
        XCTAssertTrue(model.loading)

        model.query = "https://"
        model.search(in: library)

        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.feedFailure, .invalidInput)
        XCTAssertNil(model.directoryOutcome)
        XCTAssertFalse(model.canRetryFeed)
    }

    @MainActor
    func testClearingQueryReturnsToDiscover() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let model = AddPodcastViewModel(directoryClient: PodcastDirectoryClient(), rssClient: RSSClient())
        model.query = "https://"
        model.search(in: library)
        XCTAssertEqual(model.feedFailure, .invalidInput)

        model.query = "   "
        model.queryChanged()

        XCTAssertNil(model.feedFailure)
        XCTAssertNil(model.directoryOutcome)
        XCTAssertFalse(model.showsSearchResult)
        XCTAssertFalse(model.loading)
    }

    @MainActor
    func testOpenedSearchResultsPersistAsRecentSearchesNewestFirst() async throws {
        let suite = "AddPodcastViewModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = try await LibraryStore.open(inMemory: true)
        let model = AddPodcastViewModel(
            directoryClient: PodcastDirectoryClient(), rssClient: RSSClient(), defaults: defaults
        )
        defer { model.cancelSearch() }
        let podcasts = try (0 ... AddPodcastViewModel.recentSearchLimit).map { index in
            DirectoryPodcast(
                title: "Show \(index)",
                feedURL: try XCTUnwrap(URL(string: "https://example.com/\(index).xml"))
            )
        }
        for podcast in podcasts { model.openSearchResult(podcast, in: library) }
        model.openSearchResult(podcasts[2], in: library)

        let expected = ["Show 2", "Show 5", "Show 4", "Show 3", "Show 1"]
        XCTAssertEqual(model.recentSearches.map(\.title), expected)
        let reloaded = AddPodcastViewModel(
            directoryClient: PodcastDirectoryClient(), rssClient: RSSClient(), defaults: defaults
        )
        XCTAssertEqual(reloaded.recentSearches.map(\.title), expected)
    }

    @MainActor
    func testDirectoryResultsDoNotWaitForASourceAndASourceFailureStaysItsOwn() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "Atlas"
        model.search(in: library)

        await waitUntil { model.directoryOutcome != nil && sources.calls.count == 2 }
        let directory = model.directoryOutcome
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.sourceSections.map(\.state), [.loading, .loading])

        sources.answer("radio", .failure(URLError(.badServerResponse)))
        await waitUntil { model.sourceSections.last?.state == .failed(.unavailable) }
        XCTAssertEqual(model.sourceSections.first?.state, .loading)
        XCTAssertEqual(model.directoryOutcome, directory)

        let found = try result("Found")
        sources.answer("videos", .success([found]))
        await waitUntil { model.sourceSections.first?.state == .results([found]) }
        XCTAssertEqual(model.sourceSections.last?.state, .failed(.unavailable))
        XCTAssertEqual(model.directoryOutcome, directory)
    }

    @MainActor
    func testNothingFoundIsSaidOnlyOnceEverySourceHasAnswered() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "nothing"
        model.search(in: library)

        await waitUntil { model.directoryOutcome == .noResults && sources.calls.count == 1 }
        XCTAssertTrue(model.awaitsSources)
        sources.answer("videos", .success([]))
        await waitUntil { !model.awaitsSources }
    }

    @MainActor
    func testNoSourcesAndEmptyQueriesAskNothing() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let none = FakeSources()
        let model = makeModel(none)
        model.query = "Atlas"
        model.search(in: library)
        await waitUntil { model.directoryOutcome != nil }
        XCTAssertEqual(model.sourceSections, [])
        XCTAssertEqual(none.calls.count, 0)
        XCTAssertEqual(model.introText, "Search by name. RSS links work too.")

        let sources = FakeSources("videos")
        let empty = makeModel(sources)
        empty.query = "  "
        empty.search(in: library)
        empty.searchByName()
        XCTAssertEqual(empty.sourceSections, [])
        XCTAssertEqual(sources.calls.count, 0)
    }

    @MainActor
    func testANewSubmitCancelsEarlierSourceRequestsAndDropsTheirAnswers() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "Atlas"
        model.search(in: library)
        await waitUntil { sources.calls.count == 1 }
        model.query = "Maps"
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }

        let first = sources.calls[0]
        first.finish(.success([try result("Late")]))
        await waitUntil { first.wasCancelled != nil }
        XCTAssertEqual(first.wasCancelled, true)
        XCTAssertEqual(model.sourceSections.map(\.state), [.loading])

        model.query = ""
        model.queryChanged()
        XCTAssertEqual(model.sourceSections, [])
        sources.calls[1].finish(.success([]))
        await waitUntil { sources.calls[1].wasCancelled == true }
    }

    @MainActor
    func testAPastedPageShowsASourceResultWithoutWaitingForTheOthers() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        let link = "https://feed.test/page?list=a+b"
        model.query = link
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }
        XCTAssertTrue(model.loading)
        XCTAssertNil(model.feedFailure)
        XCTAssertEqual(sources.calls.map(\.query), [link, link])

        let found = try result("Found")
        sources.answer("videos", .success([found]))
        await waitUntil { !model.loading }
        XCTAssertTrue(model.showsLinkResults)
        XCTAssertEqual(model.sourceSections.map(\.state), [.results([found]), .loading])
        XCTAssertNil(model.feedFailure)
    }

    @MainActor
    func testAPastedPageNoSourceKnowsIsNotAFeed() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "https://feed.test/page"
        model.search(in: library)
        await waitUntil { sources.calls.count == 1 }

        sources.answer("videos", .success([]))
        await waitUntil { !model.loading }

        XCTAssertNotNil(model.feedFailure)
        XCTAssertEqual(model.feedFailure.map(model.feedFailureTitle(for:)), "Not a Podcast Feed")
        XCTAssertEqual(model.failedLinkSources, [])
        XCTAssertEqual(model.sourceSections, [])
    }

    @MainActor
    func testAPastedPageWithAFailedSourceAndNoResultSaysTheSourceIsUnavailable() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "https://feed.test/page"
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }

        sources.answer("videos", .failure(URLError(.badServerResponse)))
        sources.answer("radio", .success([]))
        await waitUntil { !model.loading }

        XCTAssertEqual(model.failedLinkMessage, "videos isn’t available right now.")
        XCTAssertNil(model.feedFailure)
        model.retryFeed(in: library)
        await waitUntil { sources.calls.count == 4 }
    }

    /// Two sources, each with its own links: only the one that knows the host is asked, before the page is loaded.
    @MainActor
    func testALinkGoesFirstToTheSourceThatUnderstandsItsHost() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources([
            ProxySearchSource(id: "tube", name: "Tube", hosts: ["tube.example", "tu.example"]),
            ProxySearchSource(id: "radio", name: "Radio", hosts: ["Radio.example"])
        ])
        let model = makeModel(sources)
        defer { sources.finishAll() }
        let found = try result("Found")
        for (link, source) in [("https://www.tube.example/c/1", "tube"), ("https://tu.example/x", "tube"),
                               ("https://radio.example/show", "radio")] {
            let before = sources.calls.count
            model.query = link
            model.search(in: library)
            await waitUntil { sources.calls.count == before + 1 }
            XCTAssertEqual(sources.calls.last?.source, source)
            XCTAssertEqual(sources.calls.last?.query, link)
            sources.answer(source, .success([found]))
            await waitUntil { !model.loading }
            XCTAssertEqual(model.sourceSections.map(\.state), [.results([found])])
        }

        // It knew nothing: the link is loaded after all, and here it is a feed.
        let before = sources.calls.count
        model.query = "https://radio.example/feed.xml"
        model.search(in: library)
        await waitUntil { sources.calls.count == before + 1 }
        XCTAssertNil(model.rssPodcast)
        sources.answer("radio", .success([]))
        await waitUntil { model.rssPodcast != nil }
        XCTAssertEqual(sources.calls.count, before + 1)

        // No feed either: the other source has its turn, the first isn't asked twice.
        model.query = "https://radio.example/page"
        model.search(in: library)
        await waitUntil { sources.calls.count == before + 2 }
        sources.answer("radio", .success([]))
        await waitUntil { sources.calls.count == before + 3 }
        XCTAssertEqual(sources.calls.last?.source, "tube")
        sources.answer("tube", .success([]))
        await waitUntil { !model.loading }
        XCTAssertEqual(model.feedFailure, .invalidFeed)

        // A host that only ends alike belongs to nobody.
        model.query = "https://nottube.example/page"
        model.search(in: library)
        await waitUntil { sources.calls.count == before + 5 }
    }

    /// Following from it would send the old account's token to the new server.
    @MainActor
    func testAnAccountChangeClosesAPreviewFromTheOldAccount() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        for (address, stays) in [("https://feed.test/u/t0ken/feed/feed.xml", false), ("https://feed.test/feed.xml", true)] {
            let sources = FakeSources("videos")
            let model = makeModel(sources)
            model.openSearchResult(
                DirectoryPodcast(title: "Atlas", feedURL: try XCTUnwrap(URL(string: address))), in: library
            )
            await waitUntil { model.destination != nil }
            model.accountChanged()
            XCTAssertNotNil(model.destination)
            sources.searchAccount = UUID()
            model.accountChanged()
            XCTAssertEqual(model.destination != nil, stays, address)
        }
    }

    @MainActor
    func testASourceThatNeverAnswersGivesUp() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let model = makeModel(SilentSources(), sourceTimeout: .milliseconds(50))
        model.query = "https://tube.example/c/1"
        model.search(in: library)
        await waitUntil { !model.loading }
        XCTAssertEqual(model.failedLinkMessage, "Tube isn’t available right now.")
        XCTAssertTrue(model.canRetryFailedLink)
    }

    @MainActor
    func testAValidFeedLinkNeverAsksTheSources() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        model.query = "https://feed.test/feed.xml"
        model.search(in: library)

        await waitUntil { model.rssPodcast != nil }

        XCTAssertEqual(sources.calls.count, 0)
    }

    @MainActor
    func testTokenAddressesAreNeverRemembered() async throws {
        let suite = "AddPodcastViewModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let proxied = DirectoryPodcast(
            title: "Private", feedURL: try XCTUnwrap(URL(string: "https://proxy.test/u/secret/feed/YWJj.xml"))
        )
        let plain = try result("Plain")
        defaults.set(try JSONEncoder().encode([proxied, plain]), forKey: AddPodcastViewModel.recentSearchesKey)
        let library = try await LibraryStore.open(inMemory: true)
        let model = AddPodcastViewModel(
            directoryClient: PodcastDirectoryClient(), rssClient: RSSClient(), defaults: defaults
        )
        defer { model.cancelSearch() }

        XCTAssertEqual(model.recentSearches, [plain])
        model.openSearchResult(proxied, in: library)
        XCTAssertEqual(model.recentSearches, [plain])
        let data = try XCTUnwrap(defaults.data(forKey: AddPodcastViewModel.recentSearchesKey))
        XCTAssertEqual(try JSONDecoder().decode([DirectoryPodcast].self, from: data), [plain])
    }

    @MainActor
    func testAnotherAccountClearsSourceAnswersAndCancelsRequests() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "Atlas"
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }
        sources.answer("videos", .success([try result("Old")]))
        await waitUntil { model.sourceSections.first?.state.hasResults == true }

        sources.searchAccount = UUID()
        model.accountChanged()

        XCTAssertEqual(model.sourceSections, [])
        let pending = try XCTUnwrap(sources.calls.first { $0.source == "radio" })
        pending.finish(.success([]))
        await waitUntil { pending.wasCancelled == true }
    }

    @MainActor
    func testAPageThatDidNotLoadKeepsItsOwnErrorWhenNoSourceKnowsIt() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "https://feed.test/down"
        model.search(in: library)
        await waitUntil { sources.calls.count == 1 }

        sources.answer("videos", .failure(URLError(.badServerResponse)))
        await waitUntil { !model.loading }

        XCTAssertEqual(model.feedFailure, .httpStatus(500))
        XCTAssertTrue(model.canRetryFeed)
        XCTAssertEqual(model.failedLinkSources, [])
    }

    @MainActor
    func testSourcesSurviveAPushAndAreInterruptedByOtherExits() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "nothing"
        model.search(in: library)
        await waitUntil { model.directoryOutcome == .noResults && sources.calls.count == 1 }

        model.destination = .detail(FeedID(rawValue: "pushed"))
        model.viewDisappeared()
        XCTAssertEqual(model.sourceSections.map(\.state), [.loading])

        model.destination = nil
        model.viewDisappeared()
        XCTAssertEqual(model.sourceSections.map(\.state), [.interrupted])
        XCTAssertTrue(model.awaitsSources)

        model.retrySource("videos")
        await waitUntil { sources.calls.count == 2 }
        sources.calls[1].finish(.success([]))
        await waitUntil { !model.awaitsSources }
    }

    @MainActor
    func testOpeningAnEarlySourceResultKeepsTheDirectorySearch() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos")
        let model = makeModel(sources)
        defer {
            model.cancelSearch()
            sources.finishAll()
        }
        model.query = "Atlas"
        model.search(in: library)
        let found = try result("Found")
        model.openSearchResult(found, in: library)
        XCTAssertTrue(model.searching)
        XCTAssertTrue(model.loadingFeed)

        await waitUntil { model.directoryOutcome != nil }
    }

    @MainActor
    func testRetryingASourceAsksOnlyThatSource() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "Atlas"
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }
        sources.answer("videos", .failure(URLError(.badServerResponse)))
        await waitUntil { model.sourceSections.first?.state == .failed(.unavailable) }

        model.retrySource("videos")
        await waitUntil { sources.calls.count == 3 }

        XCTAssertEqual(sources.calls.last?.source, "videos")
        XCTAssertEqual(model.sourceSections.map(\.state), [.loading, .loading])
    }

    @MainActor
    func testABusyServerAndARefusedSignInHaveTheirOwnLines() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let sources = FakeSources("videos", "radio")
        let model = makeModel(sources)
        defer { sources.finishAll() }
        model.query = "Atlas"
        model.search(in: library)
        await waitUntil { sources.calls.count == 2 }

        sources.answer("videos", .failure(GPodderError.retryAfter(statusCode: 503, date: .distantFuture)))
        sources.answer("radio", .failure(GPodderError.authentication))
        await waitUntil { !model.sourceSections.contains { $0.state == .loading } }

        XCTAssertEqual(model.sourceSections.map { model.sourceMessage(for: $0) }, [
            "videos is busy. Try again in a moment.",
            "Sign in to your server again in Settings to search radio."
        ])
        XCTAssertEqual(model.sourceSections.map { model.canRetrySource($0) }, [true, false])
    }

    @MainActor
    private func makeModel(
        _ sources: any PodcastSearchSources, sourceTimeout: Duration = .seconds(20)
    ) -> AddPodcastViewModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SearchURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let suite = "AddPodcastViewModelTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return AddPodcastViewModel(
            directoryClient: PodcastDirectoryClient(session: session), rssClient: RSSClient(session: session),
            sources: sources, defaults: UserDefaults(suiteName: suite) ?? .standard, sourceTimeout: sourceTimeout
        )
    }

    private func result(_ title: String) throws -> DirectoryPodcast {
        DirectoryPodcast(title: title, feedURL: try XCTUnwrap(URL(string: "https://proxy.test/\(title).xml")))
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0 ..< 400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Condition never became true", file: file, line: line)
    }
}

/// Sources that answer only when the test says so.
@MainActor
private final class FakeSources: PodcastSearchSources {
    @MainActor
    final class Call {
        let source: String
        let query: String
        var continuation: CheckedContinuation<Result<[DirectoryPodcast], any Error>, Never>?
        /// Set once answered.
        var wasCancelled: Bool?

        init(source: String, query: String) {
            self.source = source
            self.query = query
        }

        func finish(_ result: Result<[DirectoryPodcast], any Error>) {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    let searchSources: [ProxySearchSource]
    var searchAccount: UUID? = UUID()
    private(set) var calls: [Call] = []

    init(_ sources: [ProxySearchSource]) { searchSources = sources }

    convenience init(_ ids: String...) {
        self.init(ids.map { ProxySearchSource(id: $0, name: $0) })
    }

    func search(source: String, query: String) async throws -> [DirectoryPodcast] {
        let call = Call(source: source, query: query)
        let result = await withCheckedContinuation { continuation in
            call.continuation = continuation
            calls.append(call)
        }
        call.wasCancelled = Task.isCancelled
        return try result.get()
    }

    func answer(_ source: String, _ result: Result<[DirectoryPodcast], any Error>) {
        calls.last { $0.source == source }?.finish(result)
    }

    func finishAll() {
        calls.forEach { $0.finish(.success([])) }
    }
}

@MainActor
private final class SilentSources: PodcastSearchSources {
    let searchSources = [ProxySearchSource(id: "tube", name: "Tube", hosts: ["tube.example"])]
    let searchAccount: UUID? = UUID()

    func search(source _: String, query _: String) async throws -> [DirectoryPodcast] {
        try await Task.sleep(for: .seconds(60))
        return []
    }
}

/// The directory finds one show unless asked for "nothing"; `feed.xml` is a feed and every other page is not.
private final class SearchURLProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url, statusCode: url.lastPathComponent == "down" ? 500 : 200,
                  httpVersion: nil, headerFields: nil
              )
        else { return }
        let body: String
        if url.host == "itunes.apple.com" {
            body = url.query?.contains("term=nothing") == true
                ? #"{"results":[]}"#
                : #"{"results":[{"collectionName":"Atlas","feedUrl":"https://feed.test/feed.xml"}]}"#
        } else if url.lastPathComponent == "feed.xml" {
            body = """
            <?xml version="1.0"?><rss version="2.0"><channel><title>Atlas</title><item><title>One</title>
            <guid>one</guid><enclosure url="https://feed.test/one.mp3" type="audio/mpeg" length="1"/></item>
            </channel></rss>
            """
        } else {
            body = "<html><body>A page</body></html>"
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
