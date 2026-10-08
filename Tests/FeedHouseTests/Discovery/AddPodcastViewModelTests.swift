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
}
