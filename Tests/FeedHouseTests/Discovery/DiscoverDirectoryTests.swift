import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class DiscoverDirectoryTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    func testEmptyLibraryPlansOnlyTheRegionChart() {
        let plan = DiscoverPlanner.plan(podcasts: [], languages: [:], region: "CZ", locale: english)

        XCTAssertEqual(plan.requests, [DiscoverPlan.Request(
            kind: .region("cz"), title: "Top in Czechia", storefront: "cz", genreID: nil, languages: []
        )])
    }

    func testPlanRanksGenresThenOtherLanguagesThenRegion() {
        let podcasts = [
            podcast("a", categories: [PodcastCategory(name: "Technology"), PodcastCategory(name: "Tech News")]),
            podcast("b", categories: [PodcastCategory(name: "Physics", parent: "Science")]),
            podcast("c", categories: [PodcastCategory(name: "Technology")]),
            podcast("d", categories: [PodcastCategory(name: "History"), PodcastCategory(name: "Unknown")]),
            podcast("e", categories: [PodcastCategory(name: "Comedy")])
        ]
        let languages: [FeedID: String] = [
            FeedID(rawValue: "a"): "uk", FeedID(rawValue: "b"): "uk", FeedID(rawValue: "c"): "en",
            FeedID(rawValue: "d"): "de", FeedID(rawValue: "e"): "uk"
        ]

        let plan = DiscoverPlanner.plan(podcasts: podcasts, languages: languages, region: "UA", locale: english)

        XCTAssertEqual(plan.requests.map(\.kind), [
            .genre(1318), .genre(1303), .genre(1487), .language("de"), .language("en"), .region("ua")
        ])
        XCTAssertEqual(plan.requests.first?.title, "Popular in Technology")
        XCTAssertEqual(plan.requests.first?.storefront, "ua")
        XCTAssertEqual(plan.requests.first?.languages, ["uk", "en", "de"])
        XCTAssertEqual(plan.requests[3].title, "Popular in German")
        XCTAssertEqual(plan.requests[3].storefront, "de")
        XCTAssertEqual(plan.requests[4].storefront, "us")
    }

    func testGenresFollowTheLeadingLanguageWhenTheRegionLanguageIsNotSubscribed() {
        let podcasts = [podcast("a", categories: [PodcastCategory(name: "Technology")])]

        let plan = DiscoverPlanner.plan(
            podcasts: podcasts, languages: [FeedID(rawValue: "a"): "en"], region: "CZ", locale: english
        )

        XCTAssertEqual(plan.requests.map(\.kind), [.genre(1318), .language("en"), .region("cz")])
        XCTAssertEqual(plan.requests[0].storefront, "us")
    }

    func testLanguageDetectorIgnoresMarkupAndShortText() {
        XCTAssertEqual(LanguageDetector.detect("<p>The biggest stories of our time, told by the best journalists.</p>"), "en")
        XCTAssertEqual(LanguageDetector.detect("Найцікавіші історії про технології та науку щотижня."), "uk")
        XCTAssertNil(LanguageDetector.detect("<b>Hi</b>"))
    }

    @MainActor
    func testLoadBuildsDedupedSectionsWithoutFollowedShows() async throws {
        StubDirectoryProtocol.handler = { url in
            if url.path == "/lookup" {
                let results = (1 ... 8).map { id in
                    "{\"collectionId\":\(id),\"collectionName\":\"Show \(id)\","
                        + "\"feedUrl\":\"https://example.com/\(id).xml\"}"
                }
                return "{\"results\":[\(results.joined(separator: ","))]}"
            }
            let ids = url.path.contains("genre=1318") ? [1, 2, 3, 4] : [2, 5, 6, 7, 8]
            let entries = ids.map { id in
                "{\"im:name\":{\"label\":\"Show \(id)\"},\"id\":{\"attributes\":{\"im:id\":\"\(id)\"}}}"
            }
            return "{\"feed\":{\"entry\":[\(entries.joined(separator: ","))]}}"
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubDirectoryProtocol.self]
        let directory = DiscoverDirectory(client: PodcastDirectoryClient(session: URLSession(configuration: configuration)))
        let followed = podcast("followed", title: "show 3", categories: [PodcastCategory(name: "Technology")])

        await directory.load(library: [followed], region: "US")

        XCTAssertEqual(directory.state, .loaded)
        XCTAssertEqual(directory.sections.map(\.kind), [.genre(1318), .region("us")])
        XCTAssertEqual(directory.sections.map { $0.podcasts.map(\.title) }, [
            ["Show 1", "Show 2", "Show 4"],
            ["Show 5", "Show 6", "Show 7", "Show 8"]
        ])
    }

    private func podcast(_ id: String, title: String? = nil, categories: [PodcastCategory]) -> StoredPodcast {
        StoredPodcast(
            feedID: FeedID(rawValue: id),
            requestedURL: URL(string: "https://feeds.example.com/\(id).xml")!,
            effectiveURL: URL(string: "https://feeds.example.com/\(id).xml")!,
            title: title ?? id.uppercased(), author: nil, description: nil,
            artworkURL: nil, websiteURL: nil, categories: categories, copyright: nil
        )
    }
}

private final class StubDirectoryProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: @Sendable (URL) -> String = { _ in "" }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.handler(url).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
