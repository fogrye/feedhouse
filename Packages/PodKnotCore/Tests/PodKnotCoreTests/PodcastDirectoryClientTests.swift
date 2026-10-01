import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PodKnotCore

@MainActor
final class PodcastDirectoryClientTests: XCTestCase {
    func testDirectoryRequestAndMapping() async throws {
        try await withRoute({ _ in
            .response(200, """
            {"results":[{"collectionName":"Field Atlas","artistName":"Aster",
            "artworkUrl600":"https://example.com/art.jpg","feedUrl":"https://example.com/feed.xml",
            "genres":["Technology","Arts","technology","Podcasts"],"primaryGenreName":"Technology",
            "releaseDate":"2026-09-20T06:00:00Z"}]}
            """)
        }) { route in
            let outcome = try await PodcastDirectoryClient(session: route.session)
                .search(query: "field atlas", country: "gb", limit: 999)
            let requests = await StubURLProtocol.requests(for: route.token)
            let url = try XCTUnwrap(requests.last?.url)
            XCTAssertEqual(queryValue("term", in: url), "field atlas")
            XCTAssertEqual(queryValue("media", in: url), "podcast")
            XCTAssertEqual(queryValue("entity", in: url), "podcast")
            XCTAssertEqual(queryValue("country", in: url), "GB")
            XCTAssertEqual(queryValue("limit", in: url), "200")
            guard case .success(let results) = outcome else {
                return XCTFail("Expected mapped result")
            }
            XCTAssertEqual(results, [DirectoryPodcast(
                title: "Field Atlas",
                author: "Aster",
                artworkURL: URL(string: "https://example.com/art.jpg"),
                feedURL: URL(string: "https://example.com/feed.xml")!,
                latestReleaseDate: ISO8601DateFormatter().date(from: "2026-09-20T06:00:00Z"),
                categories: [PodcastCategory(name: "Technology"), PodcastCategory(name: "Arts")]
            )])
        }
    }

    func testDirectoryKeepsHTTPFeedResult() async throws {
        try await withRoute({ _ in
            .response(200, #"{"results":[{"collectionName":"HTTP Podcast","feedUrl":"http://feeds.example.com/rss"}]}"#)
        }) { route in
            let outcome = try await PodcastDirectoryClient(session: route.session).search(query: "http podcast")

            XCTAssertEqual(outcome, .success([
                DirectoryPodcast(
                    title: "HTTP Podcast",
                    feedURL: URL(string: "http://feeds.example.com/rss")!
                )
            ]))
        }
    }

    func testChartRequestsGenreStorefrontAndAcceptsSingleEntry() async throws {
        try await withRoute({ _ in
            .response(200, """
            {"feed":{"entry":{"im:name":{"label":"Field Atlas"},"im:artist":{"label":"Aster"},
            "summary":{"label":"Maps."},"id":{"label":"https://podcasts.apple.com/id42","attributes":{"im:id":"42"}}}}}
            """)
        }) { route in
            let outcome = try await PodcastDirectoryClient(session: route.session)
                .topPodcasts(country: "UA", genreID: 1318, limit: 500)
            let requests = await StubURLProtocol.requests(for: route.token)
            let request = try XCTUnwrap(requests.last)
            XCTAssertEqual(request.url?.absoluteString, "https://itunes.apple.com/ua/rss/toppodcasts/limit=100/genre=1318/json")
            XCTAssertEqual(try outcome.get(), [ChartPodcast(appleID: 42, title: "Field Atlas", author: "Aster", summary: "Maps.")])
        }
    }

    func testChartKeepsRankOrderAndHandlesEmptyAndInvalidStorefronts() async throws {
        try await withRoute({ request in
            request.url!.path.hasPrefix("/us/")
                ? .response(200, """
                {"feed":{"entry":[
                {"im:name":{"label":"Second"},"id":{"attributes":{"im:id":"2"}}},
                {"im:name":{"label":" "},"id":{"attributes":{"im:id":"3"}}},
                {"im:name":{"label":"First"},"id":{"attributes":{"im:id":"1"}}}]}}
                """)
                : .response(200, #"{"feed":{"author":{"name":{"label":"iTunes Store"}}}}"#)
        }) { route in
            let client = PodcastDirectoryClient(session: route.session)

            let ranked = try await client.topPodcasts(country: "us")
            let empty = try await client.topPodcasts(country: "is", genreID: 1511)
            let invalid = try await client.topPodcasts(country: "usa")

            XCTAssertEqual(try ranked.get().map(\.appleID), [2, 1])
            XCTAssertEqual(try empty.get(), [])
            XCTAssertEqual(invalid, .failure(.invalidInput))
        }
    }

    func testLookupMapsCollectionIDsAndDropsEntriesWithoutFeeds() async throws {
        try await withRoute({ _ in
            .response(200, """
            {"results":[{"collectionId":7,"collectionName":"Field Atlas","feedUrl":"https://example.com/feed.xml","genres":["History"]},
            {"collectionId":8,"collectionName":"No Feed"},
            {"collectionName":"No ID","feedUrl":"https://example.com/other.xml"}]}
            """)
        }) { route in
            let outcome = try await PodcastDirectoryClient(session: route.session).lookup(ids: [7, 8, 7], country: "ua")
            let requests = await StubURLProtocol.requests(for: route.token)
            let url = try XCTUnwrap(requests.last?.url)
            XCTAssertEqual(queryValue("id", in: url), "7,8")
            XCTAssertEqual(queryValue("country", in: url), "UA")
            XCTAssertEqual(try outcome.get(), [7: DirectoryPodcast(
                title: "Field Atlas",
                feedURL: URL(string: "https://example.com/feed.xml")!,
                categories: [PodcastCategory(name: "History")]
            )])
        }
    }

    func testDirectoryOutcomesRemainDistinct() async throws {
        try await withRoute({ request in
            switch queryValue("term", in: request.url) {
            case "empty": return .response(200, "{\"results\":[]}")
            case "unusable": return .response(200, #"{"results":[{"collectionName":"Missing Feed"}]}"#)
            case "http": return .response(503, "")
            case "decode": return .response(200, "not json")
            default: return .failure(URLError(.notConnectedToInternet))
            }
        }) { route in
            let client = PodcastDirectoryClient(session: route.session)

            let empty = try await client.search(query: "empty")
            let unusable = try await client.search(query: "unusable")
            let http = try await client.search(query: "http")
            let decode = try await client.search(query: "decode")
            let transport = try await client.search(query: "transport")
            XCTAssertEqual(empty, .noResults)
            XCTAssertEqual(unusable, .noResults)
            XCTAssertEqual(http, .failure(.httpStatus(503)))
            XCTAssertEqual(decode, .failure(.decoding))
            XCTAssertEqual(transport, .failure(.transport(.notConnectedToInternet)))
        }
    }

    func testConcurrentRoutesDoNotReceiveEachOthersRequests() async throws {
        try await withRoute({ _ in
            .response(200, #"{"results":[{"collectionName":"First","feedUrl":"https://example.com/first.xml"}]}"#)
        }) { first in
            try await withRoute({ _ in
                .response(200, #"{"results":[{"collectionName":"Second","feedUrl":"https://example.com/second.xml"}]}"#)
            }) { second in
                async let firstOutcome = PodcastDirectoryClient(session: first.session).search(query: "first")
                async let secondOutcome = PodcastDirectoryClient(session: second.session).search(query: "second")
                let (firstResult, secondResult) = try await (firstOutcome, secondOutcome)

                XCTAssertEqual(firstResult, .success([DirectoryPodcast(title: "First", feedURL: URL(string: "https://example.com/first.xml")!)]))
                XCTAssertEqual(secondResult, .success([DirectoryPodcast(title: "Second", feedURL: URL(string: "https://example.com/second.xml")!)]))

                let firstRequests = await StubURLProtocol.requests(for: first.token)
                let secondRequests = await StubURLProtocol.requests(for: second.token)
                XCTAssertEqual(firstRequests.map { queryValue("term", in: $0.url) }, ["first"])
                XCTAssertEqual(secondRequests.map { queryValue("term", in: $0.url) }, ["second"])
            }
        }
    }
}
