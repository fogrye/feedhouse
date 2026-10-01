import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PodKnotCore

@MainActor
final class RSSClientTests: XCTestCase {
    func testRSSPreviewTracksEffectiveURLAndRejectsUnavailableFeeds() async throws {
        try await withRoute({ request in
            switch request.url!.path {
            case "/valid": return .response(200, richFeed, url: URL(string: "https://cdn.example.com/feed.xml")!)
            case "/invalid": return .response(200, "not XML")
            case "/missing": return .response(404, "")
            default: return .failure(URLError(.cancelled))
            }
        }) { route in
            let client = RSSClient(session: route.session)

            let valid = try await client.preview(url: "https://example.com/valid")
            guard case .success(let podcast) = valid else { return XCTFail("Expected preview") }
            XCTAssertEqual(podcast.requestedURL, URL(string: "https://example.com/valid")!)
            XCTAssertEqual(podcast.effectiveURL, URL(string: "https://cdn.example.com/feed.xml")!)
            let invalid = try await client.preview(url: "https://example.com/invalid")
            let missing = try await client.preview(url: "https://example.com/missing")
            XCTAssertEqual(invalid, .failure(.invalidFeed))
            XCTAssertEqual(missing, .failure(.httpStatus(404)))

            do {
                _ = try await client.preview(url: "https://example.com/cancel")
                XCTFail("Cancellation must not become a loading failure")
            } catch is CancellationError {
                // Expected.
            }
        }
    }

    func testRSSFetchRejectsOversizedAdvertisedBodyBeforeParsing() async throws {
        try await withRoute({ _ in
            .response(200, richFeed, headers: ["Content-Length": "\(RSSFeedParser.maximumFeedByteCount + 1)"])
        }) { route in
            let outcome = try await RSSClient(session: route.session).fetch(url: "https://example.com/oversized")
            XCTAssertEqual(outcome, .failure(.invalidFeed))
        }
    }

    func testRSSFetchCapsChunkedBodyWithoutContentLengthAndAcceptsSplitFeed() async throws {
        let chunk = Data(repeating: 0x20, count: 1_048_576)
        try await withRoute({ request in
            if request.url?.path == "/too-large" {
                return .chunks(200, [Data("<rss><channel><title>Show</title>".utf8)] +
                    Array(repeating: chunk, count: 21), headers: [:])
            }
            return .chunks(200, [Data("<rss><channel><title>Show</title>".utf8),
                                 Data("<item><title>Episode</title><enclosure url=\"https://example.com/a.mp3\"/></item>".utf8),
                                 Data("</channel></rss>".utf8)], headers: [:])
        }) { route in
            let client = RSSClient(session: route.session)
            let oversized = try await client.fetch(url: "https://example.com/too-large")
            XCTAssertEqual(oversized, .failure(.invalidFeed))
            guard case .modified(let podcast, _) = try await client.fetch(url: "https://example.com/split") else {
                return XCTFail("Expected split feed")
            }
            XCTAssertEqual(podcast.episodes.first?.title, "Episode")
        }
    }

    func testRSSFetchSendsRequestValidatorsExactly() async throws {
        try await withRoute({ _ in .response(200, richFeed) }) { route in
            let validators = FeedRequestValidators(
                etag: "\"feed-version\"",
                lastModified: "Tue, 16 Sep 2026 12:30:00 GMT"
            )
            let outcome = try await RSSClient(session: route.session).fetch(
                url: "https://example.com/validators",
                validators: validators
            )

            guard case .modified(_, _) = outcome else {
                return XCTFail("Expected modified feed")
            }
            let requests = await StubURLProtocol.requests(for: route.token)
            XCTAssertEqual(requests.count, 1)
            let request = try XCTUnwrap(requests.first)
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), validators.etag)
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-Modified-Since"), validators.lastModified)
        }
    }

    func testRSSFetchReturnsNotModifiedWithoutParsingBody() async throws {
        try await withRoute({ _ in
            .response(304, "not XML", headers: ["ETag": "\"unchanged\""])
        }) { route in
            let outcome = try await RSSClient(session: route.session).fetch(
                url: URL(string: "https://example.com/not-modified")!
            )

            guard case .notModified(let metadata) = outcome else {
                return XCTFail("Expected not-modified outcome")
            }
            XCTAssertEqual(metadata.etag, "\"unchanged\"")
        }
    }

    func testRSSFetchMapsModifiedFeedAndCacheMetadata() async throws {
        let now = Date(timeIntervalSince1970: 1_789_000_000)
        try await withRoute({ _ in
            .response(
                200,
                richFeed,
                headers: [
                    "ETag": "\"feed-version\"",
                    "Last-Modified": "Tue, 16 Sep 2026 12:30:00 GMT",
                    "Cache-Control": "public, max-age=300",
                    "Retry-After": "120"
                ]
            )
        }) { route in
            let outcome = try await RSSClient(session: route.session).fetch(
                url: "https://example.com/metadata",
                now: now
            )

            guard case .modified(let podcast, let metadata) = outcome else {
                return XCTFail("Expected modified feed")
            }
            XCTAssertEqual(podcast.title, "Example Show")
            XCTAssertEqual(metadata.etag, "\"feed-version\"")
            XCTAssertEqual(metadata.lastModified, "Tue, 16 Sep 2026 12:30:00 GMT")
            XCTAssertEqual(metadata.cacheExpiration, now.addingTimeInterval(300))
            XCTAssertEqual(metadata.retryAfter, now.addingTimeInterval(120))
        }
    }

    func testRSSFetchPreservesRetryAfterForHTTPFailures() async throws {
        let now = Date(timeIntervalSince1970: 1_789_000_000)
        try await withRoute({ _ in
            .response(503, "", headers: ["Retry-After": "120"])
        }) { route in
            let outcome = try await RSSClient(session: route.session).fetch(
                url: "https://example.com/unavailable",
                now: now
            )

            guard case .failure(.httpStatus(503), let metadata) = outcome else {
                return XCTFail("Expected HTTP 503 with response metadata")
            }
            XCTAssertEqual(metadata?.retryAfter, now.addingTimeInterval(120))
        }
    }

    func testRSSFetchUsesExpiresWhenCacheControlHasNoMaxAge() async throws {
        try await withRoute({ _ in
            .response(
                200,
                richFeed,
                headers: [
                    "Cache-Control": "public",
                    "Expires": "Thu, 01 Jan 1970 00:00:00 GMT"
                ]
            )
        }) { route in
            let outcome = try await RSSClient(session: route.session).fetch(url: "https://example.com/expires")

            guard case .modified(_, let metadata) = outcome else {
                return XCTFail("Expected modified feed")
            }
            XCTAssertEqual(metadata.cacheExpiration, Date(timeIntervalSince1970: 0))
        }
    }
}
