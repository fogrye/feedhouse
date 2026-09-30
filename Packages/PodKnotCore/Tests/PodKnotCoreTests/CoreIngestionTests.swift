import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PodKnotCore

@MainActor
final class CoreIngestionTests: XCTestCase {
    func testMinimalValidFeedMapsPodcastAndPlayableEpisode() throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "minimal-feed", withExtension: "xml"))
        let result = RSSFeedParser().parse(
            try Data(contentsOf: fixture),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result else {
            return XCTFail("Expected a valid podcast")
        }
        XCTAssertEqual(podcast.episodes.count, 1)
        let episode = try XCTUnwrap(podcast.episodes.first)
        XCTAssertEqual(podcast.title, "Minimal Feed")
        XCTAssertEqual(podcast.description, "A deterministic RSS fixture.")
        XCTAssertEqual(podcast.websiteURL, URL(string: "https://example.com/podcast"))
        XCTAssertEqual(episode.guid, "https://example.com/podcast/episodes/one")
        XCTAssertEqual(episode.enclosureURL, URL(string: "https://example.com/podcast/episodes/one.mp3"))
        XCTAssertEqual(episode.duration, 90)
        XCTAssertEqual(episode.chapters, [])
        XCTAssertEqual(podcast.categories, [])
        XCTAssertNil(podcast.copyright)
    }

    func testWebsiteLinkRequiresHTTPURLAtChannelLevel() {
        for link in ["ftp://example.com", "https://", "/relative", "not a website"] {
            let feed = "<rss><channel><title>Show</title><link>\(link)</link></channel></rss>"
            guard case .success(let podcast) = RSSFeedParser().parse(
                Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
            ) else { return XCTFail("Expected valid feed") }
            XCTAssertNil(podcast.websiteURL, "Unexpected website for \(link)")
        }
    }

    func testParserMapsRSSAndITunesFields() {
        let result = RSSFeedParser().parse(
            Data(richFeed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected a valid playable episode")
        }
        XCTAssertEqual(podcast.title, "Example Show")
        XCTAssertEqual(podcast.author, "Publisher")
        XCTAssertEqual(podcast.artworkURL, URL(string: "https://example.com/show.jpg"))
        XCTAssertNil(podcast.websiteURL)
        XCTAssertEqual(episode.guid, "episode-guid")
        XCTAssertEqual(episode.enclosureURL, URL(string: "https://example.com/episode.mp3"))
        XCTAssertEqual(episode.duration, 3_723)
        XCTAssertEqual(episode.artworkURL, URL(string: "https://example.com/episode.jpg"))
        XCTAssertNotNil(episode.publicationDate)
        XCTAssertEqual(podcast.description, "Show notes")
        XCTAssertEqual(episode.description, "Episode notes")
    }

    func testPlainAuthorFillsInWithoutOverridingITunesAuthor() throws {
        let feed = """
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
          <channel>
            <title>Plain</title><author>Plain Studio</author>
            <item><title>One</title><author>Plain Host</author><enclosure url="https://example.com/one.mp3"/></item>
            <item>
              <title>Two</title><itunes:author>iTunes Host</itunes:author><author>Plain Host</author>
              <enclosure url="https://example.com/two.mp3"/>
            </item>
          </channel>
        </rss>
        """
        let outcome = RSSFeedParser().parse(Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed")!)
        guard case .success(let podcast) = outcome else { return XCTFail("Expected valid podcast") }
        XCTAssertEqual(podcast.author, "Plain Studio")
        XCTAssertEqual(podcast.episodes.map(\.author), ["Plain Host", "iTunes Host"])

        let both = feed.replacingOccurrences(
            of: "<author>Plain Studio</author>",
            with: "<author>Plain Studio</author><itunes:author>iTunes Studio</itunes:author>"
        )
        guard case .success(let preferred) = RSSFeedParser().parse(
            Data(both.utf8), requestedURL: URL(string: "https://example.com/feed")!
        ) else { return XCTFail("Expected valid podcast") }
        XCTAssertEqual(preferred.author, "iTunes Studio")
    }

    func testNestedAndUnsupportedNamespaceMetadataCannotReplaceOwnedFields() throws {
        let feed = """
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
             xmlns:content="http://purl.org/rss/1.0/modules/content/"
             xmlns:ext="https://example.com/extension">
          <channel>
            <title>Show</title><description>Show notes</description>
            <image><title>Artwork</title><description>Artwork caption</description><url>https://example.com/show.jpg</url></image>
            <ext:title>Foreign show</ext:title><ext:description>Foreign show notes</ext:description>
            <item>
              <title>Episode</title><description>Episode notes</description>
              <ext:title>Foreign episode</ext:title><ext:description>Foreign episode notes</ext:description>
              <itunes:image href="https://example.com/episode.jpg"><ext:title>Image title</ext:title></itunes:image>
              <ext:enclosure url="https://example.com/other.mp3"/>
              <enclosure url="https://example.com/episode.mp3"/>
            </item>
          </channel>
        </rss>
        """
        let outcome = RSSFeedParser().parse(Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed")!)
        guard case .success(let podcast) = outcome else { return XCTFail("Expected valid podcast") }
        let episode = try XCTUnwrap(podcast.episodes.first)
        XCTAssertEqual(podcast.title, "Show")
        XCTAssertEqual(podcast.description, "Show notes")
        XCTAssertEqual(podcast.artworkURL, URL(string: "https://example.com/show.jpg"))
        XCTAssertEqual(episode.title, "Episode")
        XCTAssertEqual(episode.description, "Episode notes")
        XCTAssertEqual(episode.enclosureURL, URL(string: "https://example.com/episode.mp3"))
        XCTAssertEqual(episode.artworkURL, URL(string: "https://example.com/episode.jpg"))
    }

    func testEscapedHTMLSpaceInShowDescriptionDecodesForDisplay() {
        let feed = """
        <rss version="2.0"><channel><title>Show</title>
        <description>Our lives&amp;nbsp;and yours.</description>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ), let description = podcast.description else {
            return XCTFail("Expected a valid show description")
        }
        XCTAssertEqual(RSSFeedText.decodeHTMLEntities(description), "Our lives and yours.")
    }

    func testParserRetainsTopLevelCategoriesInFeedOrder() {
        let feed = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Show</title>
        <itunes:category text=" Arts "/>
        <itunes:category text="Education"/>
        <itunes:category text=" Technology "/>
        <itunes:category text="Arts"/>
        <copyright> © 2026 Publisher </copyright>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid feed") }

        XCTAssertEqual(podcast.categories.map(\.displayName), ["Arts", "Education", "Technology"])
        XCTAssertEqual(podcast.copyright, "© 2026 Publisher")
    }

    func testParserRetainsMixedRSSAndITunesCategoriesInFeedOrder() {
        let feed = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Show</title>
        <category> Technology </category>
        <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
        <category>Technology</category>
        <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid feed") }

        XCTAssertEqual(podcast.categories.map(\.displayName), ["Technology", "Arts › Design"])
    }

    func testParserRetainsNestedLeavesAndSiblingOrder() {
        let feed = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Show</title>
        <itunes:category text="Arts">
          <itunes:category text=" Design "/>
          <itunes:category text="Books"/>
        </itunes:category>
        <itunes:category text="Education"><itunes:category text="How To"/></itunes:category>
        <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
        <itunes:category text=" "/>
        <category>  </category>
        <itunes:category text="Technology"/>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid feed") }

        XCTAssertEqual(podcast.categories.map(\.displayName), [
            "Arts › Design", "Arts › Books", "Education › How To", "Technology"
        ])
        XCTAssertEqual(podcast.categories.first, PodcastCategory(name: "Design", parent: "Arts"))
    }

    func testParserIgnoresItemOnlyMetadata() {
        let feed = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Show</title><item><title>Episode</title>
        <category>News</category><itunes:category text="Arts"/>
        <copyright>Episode copyright</copyright>
        <enclosure url="https://example.com/episode.mp3"/>
        </item></channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid feed") }

        XCTAssertEqual(podcast.categories, [])
        XCTAssertNil(podcast.copyright)
        XCTAssertEqual(podcast.episodes.count, 1)
    }

    func testParserPrefersContentEncodedOverDescription() {
        let result = RSSFeedParser().parse(
            Data(feedWithContentEncoded.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected a valid playable episode")
        }
        XCTAssertEqual(episode.description, "<p>Rich <em>HTML</em> notes.</p><ul><li>One</li><li>Two</li></ul>")
        XCTAssertEqual(podcast.description, "Channel description")
    }

    func testParserKeepsValidInlineChaptersAndIgnoresMalformedEntries() {
        let result = RSSFeedParser().parse(
            Data(feedWithInlineChapters.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected chapters to not invalidate the podcast")
        }
        XCTAssertEqual(episode.chapters, [
            Chapter(title: "Opening", startTime: 0),
            Chapter(title: "Middle", startTime: 62.5),
            Chapter(title: "Later", startTime: 3_723.25)
        ])
    }

    func testParserExtractsVergeStyleTimestampChaptersFromHTMLNotes() {
        let result = RSSFeedParser().parse(
            Data(feedWithHTMLTimestampChapters.utf8),
            requestedURL: URL(string: "https://feeds.megaphone.fm/vergecast")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected timestamp chapters to not invalidate the podcast")
        }
        XCTAssertEqual(episode.chapters, [
            Chapter(title: "Welcome & headlines", startTime: 0),
            Chapter(title: "Version History", startTime: 30),
            Chapter(title: "The final segment", startTime: 3_723)
        ])
        XCTAssertEqual(episode.description, "<p>News and links.</p>")
    }

    func testParserPrefersExplicitChaptersOverHTMLTimestamps() {
        let result = RSSFeedParser().parse(
            Data(feedWithExplicitAndHTMLChapters.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected explicit chapters to not invalidate the podcast")
        }
        XCTAssertEqual(episode.chapters, [Chapter(title: "Authoritative", startTime: 15)])
    }

    func testParserHidesTimestampListEvenWhenExplicitChaptersExist() {
        let result = RSSFeedParser().parse(
            Data(feedWithExplicitChaptersAndTimestampNotes.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected explicit chapters to not invalidate the podcast")
        }
        XCTAssertEqual(episode.chapters, [Chapter(title: "Authoritative", startTime: 15)])
        XCTAssertEqual(episode.description, "<p>Notes.</p>")
    }

    func testParserKeepsMissingArtworkAbsent() {
        let result = RSSFeedParser().parse(
            Data(feedWithoutArtwork.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected a valid playable episode")
        }
        XCTAssertNil(podcast.artworkURL)
        XCTAssertNil(episode.artworkURL)
    }

    func testParserRejectsMalformedAndDuplicateGUIDsAndStabilizesMissingGUID() {
        let malformed = RSSFeedParser().parse(
            Data("<rss><channel>".utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )
        XCTAssertEqual(malformed, .failure(.invalidFeed))
        XCTAssertEqual(
            RSSFeedParser().parse(
                Data(duplicateAndMissingGUIDFeed.utf8),
                requestedURL: URL(string: "https://example.com/feed.xml")!
            ),
            .failure(.invalidFeed)
        )

        let result = RSSFeedParser().parse(
            Data(missingGUIDFeed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )
        guard case .success(let podcast) = result,
              let episode = podcast.episodes.first
        else {
            return XCTFail("Expected missing GUID fallback")
        }
        let feedID = FeedID(rawValue: "stored-feed")
        XCTAssertEqual(episode.guid, "https://example.com/three.mp3")
        XCTAssertEqual(episode.id(for: feedID), EpisodeID(feedID: feedID, guid: "https://example.com/three.mp3"))
    }

    func testParserRejectsFeedAboveMemorySafetyLimit() {
        let oversized = Data(repeating: 0x20, count: RSSFeedParser.maximumFeedByteCount + 1)

        XCTAssertEqual(
            RSSFeedParser().parse(
                oversized,
                requestedURL: URL(string: "https://example.com/feed.xml")!
            ),
            .failure(.invalidFeed)
        )
    }

    func testHTTPAndHTTPSNormalizerCanonicalizesWebFeedURLs() {
        XCTAssertEqual(
            FeedURLNormalizer.normalize("http://EXAMPLE.com:80/feed.xml#fragment"),
            URL(string: "http://example.com/feed.xml")
        )
        XCTAssertEqual(
            FeedURLNormalizer.normalize(" Example.COM/feed.xml#fragment "),
            URL(string: "https://example.com/feed.xml")
        )
        XCTAssertNil(FeedURLNormalizer.normalize("ftp://example.com/feed.xml"))
    }

    func testDirectoryRequestAndMapping() async throws {
        let route = try await makeSession { _ in
            .response(200, """
            {"results":[{"collectionName":"Field Atlas","artistName":"Aster",
            "artworkUrl600":"https://example.com/art.jpg","feedUrl":"https://example.com/feed.xml",
            "genres":["Technology","Arts","technology","Podcasts"],"primaryGenreName":"Technology",
            "releaseDate":"2026-09-20T06:00:00Z"}]}
            """)
        }

        let outcome = try await PodcastDirectoryClient(session: route.session).search(query: "field atlas", country: "gb", limit: 999)
        let requests = await StubURLProtocol.requests(for: route.token)
        let request = try XCTUnwrap(requests.last)
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "term" })?.value, "field atlas")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "media" })?.value, "podcast")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "entity" })?.value, "podcast")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "country" })?.value, "GB")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "limit" })?.value, "200")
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
        await StubURLProtocol.remove(token: route.token)
    }

    func testDirectoryKeepsHTTPFeedResult() async throws {
        let route = try await makeSession { _ in
            .response(200, #"{"results":[{"collectionName":"HTTP Podcast","feedUrl":"http://feeds.example.com/rss"}]}"#)
        }

        let outcome = try await PodcastDirectoryClient(session: route.session).search(query: "http podcast")

        XCTAssertEqual(outcome, .success([
            DirectoryPodcast(
                title: "HTTP Podcast",
                feedURL: URL(string: "http://feeds.example.com/rss")!
            )
        ]))
        await StubURLProtocol.remove(token: route.token)
    }

    func testChartRequestsGenreStorefrontAndAcceptsSingleEntry() async throws {
        let route = try await makeSession { _ in
            .response(200, """
            {"feed":{"entry":{"im:name":{"label":"Field Atlas"},"im:artist":{"label":"Aster"},
            "summary":{"label":"Maps."},"id":{"label":"https://podcasts.apple.com/id42","attributes":{"im:id":"42"}}}}}
            """)
        }

        let outcome = try await PodcastDirectoryClient(session: route.session)
            .topPodcasts(country: "UA", genreID: 1318, limit: 500)
        let requests = await StubURLProtocol.requests(for: route.token)
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.url?.absoluteString, "https://itunes.apple.com/ua/rss/toppodcasts/limit=100/genre=1318/json")
        XCTAssertEqual(try outcome.get(), [ChartPodcast(appleID: 42, title: "Field Atlas", author: "Aster", summary: "Maps.")])
        await StubURLProtocol.remove(token: route.token)
    }

    func testChartKeepsRankOrderAndHandlesEmptyAndInvalidStorefronts() async throws {
        let route = try await makeSession { request in
            request.url!.path.hasPrefix("/us/")
                ? .response(200, """
                {"feed":{"entry":[
                {"im:name":{"label":"Second"},"id":{"attributes":{"im:id":"2"}}},
                {"im:name":{"label":" "},"id":{"attributes":{"im:id":"3"}}},
                {"im:name":{"label":"First"},"id":{"attributes":{"im:id":"1"}}}]}}
                """)
                : .response(200, #"{"feed":{"author":{"name":{"label":"iTunes Store"}}}}"#)
        }
        let client = PodcastDirectoryClient(session: route.session)

        let ranked = try await client.topPodcasts(country: "us")
        let empty = try await client.topPodcasts(country: "is", genreID: 1511)
        let invalid = try await client.topPodcasts(country: "usa")

        XCTAssertEqual(try ranked.get().map(\.appleID), [2, 1])
        XCTAssertEqual(try empty.get(), [])
        XCTAssertEqual(invalid, .failure(.invalidInput))
        await StubURLProtocol.remove(token: route.token)
    }

    func testLookupMapsCollectionIDsAndDropsEntriesWithoutFeeds() async throws {
        let route = try await makeSession { _ in
            .response(200, """
            {"results":[{"collectionId":7,"collectionName":"Field Atlas","feedUrl":"https://example.com/feed.xml","genres":["History"]},
            {"collectionId":8,"collectionName":"No Feed"},
            {"collectionName":"No ID","feedUrl":"https://example.com/other.xml"}]}
            """)
        }

        let outcome = try await PodcastDirectoryClient(session: route.session).lookup(ids: [7, 8, 7], country: "ua")
        let requests = await StubURLProtocol.requests(for: route.token)
        let request = try XCTUnwrap(requests.last)
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "id" })?.value, "7,8")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "country" })?.value, "UA")
        XCTAssertEqual(try outcome.get(), [7: DirectoryPodcast(
            title: "Field Atlas",
            feedURL: URL(string: "https://example.com/feed.xml")!,
            categories: [PodcastCategory(name: "History")]
        )])
        await StubURLProtocol.remove(token: route.token)
    }

    func testApplePodcastGenreResolvesFeedAndDirectoryCategories() {
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Technology"))?.id, 1318)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Daily News"))?.id, 1489)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Physics", parent: "Science"))?.id, 1533)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Hobbies", parent: "Leisure"))?.name, "Leisure")
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "games & hobbies"))?.id, 1502)
        XCTAssertNil(ApplePodcastGenre(category: PodcastCategory(name: "Podcasts")))
    }

    func testDirectoryOutcomesRemainDistinct() async throws {
        let route = try await makeSession { request in
            switch URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first(where: { $0.name == "term" })!.value! {
            case "empty": return .response(200, "{\"results\":[]}")
            case "unusable": return .response(200, #"{"results":[{"collectionName":"Missing Feed"}]}"#)
            case "http": return .response(503, "")
            case "decode": return .response(200, "not json")
            default: return .failure(URLError(.notConnectedToInternet))
            }
        }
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
        await StubURLProtocol.remove(token: route.token)
    }

    func testRSSPreviewTracksEffectiveURLAndRejectsUnavailableFeeds() async throws {
        let route = try await makeSession { request in
            switch request.url!.path {
            case "/valid": return .response(200, richFeed, url: URL(string: "https://cdn.example.com/feed.xml")!)
            case "/invalid": return .response(200, "not XML")
            case "/missing": return .response(404, "")
            default: return .failure(URLError(.cancelled))
            }
        }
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
        await StubURLProtocol.remove(token: route.token)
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

    func testConcurrentRoutesDoNotReceiveEachOthersRequests() async throws {
        let first = try await makeSession { _ in
            .response(200, #"{"results":[{"collectionName":"First","feedUrl":"https://example.com/first.xml"}]}"#)
        }
        let second = try await makeSession { _ in
            .response(200, #"{"results":[{"collectionName":"Second","feedUrl":"https://example.com/second.xml"}]}"#)
        }

        async let firstOutcome = PodcastDirectoryClient(session: first.session).search(query: "first")
        async let secondOutcome = PodcastDirectoryClient(session: second.session).search(query: "second")
        let (firstResult, secondResult) = try await (firstOutcome, secondOutcome)

        XCTAssertEqual(firstResult, .success([DirectoryPodcast(title: "First", feedURL: URL(string: "https://example.com/first.xml")!)]))
        XCTAssertEqual(secondResult, .success([DirectoryPodcast(title: "Second", feedURL: URL(string: "https://example.com/second.xml")!)]))

        let firstRequests = await StubURLProtocol.requests(for: first.token)
        let secondRequests = await StubURLProtocol.requests(for: second.token)
        XCTAssertEqual(firstRequests.count, 1)
        XCTAssertEqual(secondRequests.count, 1)
        XCTAssertEqual(URLComponents(url: firstRequests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "term" })?.value, "first")
        XCTAssertEqual(URLComponents(url: secondRequests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "term" })?.value, "second")
        await StubURLProtocol.remove(token: first.token)
        await StubURLProtocol.remove(token: second.token)
    }

    private func withRoute<Result>(
        _ handler: @escaping @Sendable (URLRequest) -> StubURLProtocol.Response,
        operation: (TestRoute) async throws -> Result
    ) async throws -> Result {
        let route = try await makeSession(handler)
        do {
            let result = try await operation(route)
            await StubURLProtocol.remove(token: route.token)
            return result
        } catch {
            await StubURLProtocol.remove(token: route.token)
            throw error
        }
    }

    private func makeSession(_ handler: @escaping @Sendable (URLRequest) -> StubURLProtocol.Response) async throws -> TestRoute {
        let token = UUID().uuidString
        await StubURLProtocol.install(token: token, handler: handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-PodKnot-Test-Route": token]
        return TestRoute(session: URLSession(configuration: configuration), token: token)
    }

    private struct TestRoute: Sendable {
        let session: URLSession
        let token: String
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    enum Response: Sendable {
        case response(Int, String, url: URL? = nil, headers: [String: String] = [:])
        case chunks(Int, [Data], headers: [String: String])
        case failure(URLError)
    }

    private static let routes = RouteRegistry()
    private lazy var loading = Loading(urlProtocol: self)


    static func install(
        token: String,
        handler: @escaping @Sendable (URLRequest) -> Response
    ) async {
        await routes.install(token: token, handler: handler)
    }

    static func requests(for token: String) async -> [URLRequest] {
        await routes.requests(for: token)
    }

    static func remove(token: String) async {
        await routes.remove(token: token)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-PodKnot-Test-Route") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = request
        guard let token = request.value(forHTTPHeaderField: "X-PodKnot-Test-Route") else {
            return
        }
        let routes = Self.routes
        let callback = loading
        Task { [routes, callback, request, token] in
            let result = await routes.respond(to: request, token: token)
            callback.complete(result, for: request)
        }
    }

    override func stopLoading() {
        loading.cancel()
    }

    // The lock serializes cancellation against the non-Sendable URLProtocol callback lifecycle.
    private final class Loading: @unchecked Sendable {
        private let lock = NSLock()
        private var urlProtocol: StubURLProtocol?
        private var isFinished = false

        init(urlProtocol: StubURLProtocol) {
            self.urlProtocol = urlProtocol
        }

        func cancel() {
            lock.lock()
            isFinished = true
            urlProtocol = nil
            lock.unlock()
        }

        func complete(_ result: Response, for request: URLRequest) {
            lock.lock()
            guard !isFinished, let urlProtocol, let client = urlProtocol.client else {
                lock.unlock()
                return
            }
            isFinished = true
            self.urlProtocol = nil
            lock.unlock()

            switch result {
            case .response(let statusCode, let body, let responseURL, let headers):
                let url = responseURL ?? request.url!
                let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
                client.urlProtocol(urlProtocol, didReceive: response, cacheStoragePolicy: .notAllowed)
                client.urlProtocol(urlProtocol, didLoad: Data(body.utf8))
                client.urlProtocolDidFinishLoading(urlProtocol)
            case .chunks(let statusCode, let chunks, let headers):
                let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
                client.urlProtocol(urlProtocol, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    client.urlProtocol(urlProtocol, didLoad: chunk)
                }
                client.urlProtocolDidFinishLoading(urlProtocol)
            case .failure(let error):
                client.urlProtocol(urlProtocol, didFailWithError: error)
            }
        }
    }

    private actor RouteRegistry {
        private var handlers = [String: @Sendable (URLRequest) -> Response]()
        private var recordedRequests = [String: [URLRequest]]()

        func install(token: String, handler: @escaping @Sendable (URLRequest) -> Response) {
            handlers[token] = handler
            recordedRequests[token] = []
        }

        func requests(for token: String) -> [URLRequest] {
            recordedRequests[token, default: []]
        }
        func remove(token: String) {
            handlers[token] = nil
            recordedRequests[token] = nil
        }


        func respond(to request: URLRequest, token: String) -> Response {
            recordedRequests[token, default: []].append(request)
            return handlers[token]?(request) ?? .failure(URLError(.badServerResponse))
        }
    }
}
private let richFeed = """
<?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Example Show</title><itunes:author>Publisher</itunes:author><description>Show notes</description><itunes:image href="https://example.com/show.jpg"/><item><title>Episode</title><guid>episode-guid</guid><description>Episode notes</description><pubDate>Tue, 16 Sep 2026 12:30:00 +0000</pubDate><itunes:duration>01:02:03</itunes:duration><itunes:image href="https://example.com/episode.jpg"/><enclosure url="https://example.com/episode.mp3" type="audio/mpeg"/></item></channel></rss>
"""

private let feedWithContentEncoded = """
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
<channel>
<title>Show</title>
<description>Channel description</description>
<item>
<title>Episode</title>
<guid>one</guid>
<description>Fallback description</description>
<content:encoded><![CDATA[<p>Rich <em>HTML</em> notes.</p><ul><li>One</li><li>Two</li></ul>]]></content:encoded>
<enclosure url="https://example.com/one.mp3"/>
</item>
</channel>
</rss>
"""

private let feedWithoutArtwork = """
<rss version="2.0"><channel><title>Show</title><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/></item></channel></rss>
"""

private let duplicateAndMissingGUIDFeed = """
<rss version="2.0"><channel><title>Show</title><item><title>One</title><guid>shared</guid><enclosure url="https://example.com/one.mp3"/></item><item><title>Two</title><guid>shared</guid><enclosure url="https://example.com/two.mp3"/></item><item><title>Three</title><enclosure url="https://example.com/three.mp3"/></item></channel></rss>
"""

private let missingGUIDFeed = """
<rss version="2.0"><channel><title>Show</title><item><title>Three</title><enclosure url="https://example.com/three.mp3"/></item></channel></rss>
"""

private let feedWithInlineChapters = """
<rss version="2.0" xmlns:psc="https://podlove.org/simple-chapters"><channel><title>Show</title><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/><psc:chapters><psc:chapter start="01:02.5" title="Middle"/><psc:chapter start="0" title="Opening"/><psc:chapter start="01:02.5" title="Duplicate"/><psc:chapter start="01:02:03.25" title="Later"/><psc:chapter start="no" title="Invalid"/><psc:chapter start="-1" title="Negative"/><psc:chapter start="NaN" title="Nonfinite"/><psc:chapter start="30" title="  "/></psc:chapters></item></channel></rss>
"""

private let feedWithHTMLTimestampChapters = """
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel><title>The Vergecast</title><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/><content:encoded><![CDATA[<p>News and links.</p><p>0:00 Welcome &amp; headlines<br>00:30 Version History<br />1:02:03 The final segment</p>]]></content:encoded></item></channel></rss>
"""

private let feedWithExplicitChaptersAndTimestampNotes = """
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:psc="https://podlove.org/simple-chapters"><channel><title>Show</title><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/><content:encoded><![CDATA[<p>Notes.</p><p>Timestamps:</p><p>(0:00) Intro</p><p>(0:15) Topic</p><p>(1:00) Outro</p>]]></content:encoded><psc:chapters><psc:chapter start="15" title="Authoritative"/></psc:chapters></item></channel></rss>
"""

private let feedWithExplicitAndHTMLChapters = """
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:psc="https://podlove.org/simple-chapters"><channel><title>Show</title><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/><content:encoded><![CDATA[0:00 Fallback<br>1:00 Ignored]]></content:encoded><psc:chapters><psc:chapter start="15" title="Authoritative"/></psc:chapters></item></channel></rss>
"""
