import Foundation
import XCTest
@testable import FeedHouseCore

final class RSSFeedParserTests: XCTestCase {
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

    func testFeedHouseSegmentsURLIsReadPerItem() throws {
        let feed = """
        <rss xmlns:feedhouse="https://feedhouse.app/ns/1.0"><channel><title>Show</title>
        <item><guid>a</guid><title>A</title><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/>
        <feedhouse:segments url="https://example.com/a.json" type="application/json"/></item>
        <item><guid>b</guid><title>B</title><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/></item>
        <item><guid>c</guid><title>C</title><enclosure url="https://example.com/c.mp3" type="audio/mpeg"/>
        <feedhouse:segments url="not a url"/></item>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid podcast") }
        XCTAssertEqual(podcast.episodes.map(\.segmentsURL), [URL(string: "https://example.com/a.json"), nil, nil])
    }

    func testFeedHouseProviderIsReadFromTheChannel() throws {
        let cases: [(String, String?)] = [
            ("<feedhouse:provider> videos </feedhouse:provider>", "videos"),
            ("<feedhouse:provider> </feedhouse:provider>", nil),
            ("", nil)
        ]
        for (element, expected) in cases {
            let feed = "<rss xmlns:feedhouse=\"https://feedhouse.app/ns/1.0\"><channel><title>Show</title>"
                + element + "</channel></rss>"
            guard case .success(let podcast) = RSSFeedParser().parse(
                Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
            ) else { return XCTFail("Expected a valid podcast") }
            XCTAssertEqual(podcast.provider, expected)
        }
    }

    func testPodcastChaptersURLIsReadPerItem() throws {
        let feed = """
        <rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Show</title>
        <item><guid>a</guid><title>A</title><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/>
        <podcast:chapters url="https://example.com/a-chapters.json" type="application/json+chapters"/></item>
        <item><guid>b</guid><title>B</title><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/></item>
        <item><guid>c</guid><title>C</title><enclosure url="https://example.com/c.mp3" type="audio/mpeg"/>
        <podcast:chapters url="not a url"/></item>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid podcast") }
        XCTAssertEqual(
            podcast.episodes.map(\.chaptersURL), [URL(string: "https://example.com/a-chapters.json"), nil, nil]
        )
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

    func testEmptyElementsKeepValuesASiblingAlreadySet() throws {
        // Seen on podbean and simplecast feeds: an empty itunes:summary after a real description.
        let feed = """
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
          <title>Show</title>
          <description>Show notes</description><itunes:summary></itunes:summary>
          <author>Plain Studio</author><itunes:author></itunes:author>
          <itunes:image href="https://example.com/art.jpg"/><image><url></url></image>
          <item>
            <title>One</title>
            <description><![CDATA[Episode notes]]></description><itunes:summary></itunes:summary>
            <enclosure url="https://example.com/one.mp3" type="audio/mpeg"/>
          </item>
        </channel></rss>
        """
        let outcome = RSSFeedParser().parse(Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed")!)
        guard case .success(let podcast) = outcome else { return XCTFail("Expected valid podcast") }
        XCTAssertEqual(podcast.description, "Show notes")
        XCTAssertEqual(podcast.author, "Plain Studio")
        XCTAssertEqual(podcast.artworkURL, URL(string: "https://example.com/art.jpg"))
        XCTAssertEqual(podcast.episodes.first?.description, "Episode notes")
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

    func testDurationsNoEpisodeCanHaveAreUnknown() {
        for (value, expected) in [("1e300", nil), ("-5", nil), ("nan", nil), ("99999:00:00", nil),
                                  ("1:02:03", 3_723), ("48:00:00", 172_800)] as [(String, TimeInterval?)] {
            let feed = """
            <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Show</title>
            <item><guid>a</guid><title>A</title><itunes:duration>\(value)</itunes:duration>
            <enclosure url="https://example.com/a.mp3" type="audio/mpeg"/></item></channel></rss>
            """
            guard case .success(let podcast) = RSSFeedParser().parse(
                Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
            ) else { return XCTFail("Expected a valid feed for \(value)") }
            XCTAssertEqual(podcast.episodes.count, 1)
            XCTAssertEqual(podcast.episodes.first?.duration, expected, value)
        }
    }

    func testParserRetainsDistinctChannelCategoriesInFeedOrder() {
        let cases: [(label: String, channel: String, expected: [PodcastCategory])] = [
            ("top-level iTunes categories", """
            <itunes:category text=" Arts "/>
            <itunes:category text="Education"/>
            <itunes:category text=" Technology "/>
            <itunes:category text="Arts"/>
            """, [PodcastCategory(name: "Arts"), PodcastCategory(name: "Education"), PodcastCategory(name: "Technology")]),
            ("mixed RSS and iTunes categories", """
            <category> Technology </category>
            <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
            <category>Technology</category>
            <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
            """, [PodcastCategory(name: "Technology"), PodcastCategory(name: "Design", parent: "Arts")]),
            ("nested leaves, sibling order and blank entries", """
            <itunes:category text="Arts">
              <itunes:category text=" Design "/>
              <itunes:category text="Books"/>
            </itunes:category>
            <itunes:category text="Education"><itunes:category text="How To"/></itunes:category>
            <itunes:category text="Arts"><itunes:category text="Design"/></itunes:category>
            <itunes:category text=" "/>
            <category>  </category>
            <itunes:category text="Technology"/>
            """, [
                PodcastCategory(name: "Design", parent: "Arts"),
                PodcastCategory(name: "Books", parent: "Arts"),
                PodcastCategory(name: "How To", parent: "Education"),
                PodcastCategory(name: "Technology")
            ])
        ]

        for (label, channel, expected) in cases {
            let feed = """
            <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title>
            \(channel)
            </channel></rss>
            """
            guard case .success(let podcast) = RSSFeedParser().parse(
                Data(feed.utf8),
                requestedURL: URL(string: "https://example.com/feed.xml")!
            ) else { XCTFail("Expected a valid feed: \(label)"); continue }

            XCTAssertEqual(podcast.categories, expected, label)
        }
    }

    func testParserTrimsChannelCopyright() {
        let feed = """
        <rss version="2.0"><channel><title>Show</title>
        <copyright> © 2026 Publisher </copyright>
        </channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected a valid feed") }

        XCTAssertEqual(podcast.copyright, "© 2026 Publisher")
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

    func testEpisodeLimitKeepsFirstEpisodesAndChannelMetadata() throws {
        let result = RSSFeedParser(episodeLimit: 2).parse(
            Data(Self.fiveItemFeed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result else { return XCTFail("Expected a capped parse to succeed") }
        XCTAssertEqual(podcast.title, "Capped Show")
        XCTAssertEqual(podcast.artworkURL, URL(string: "https://example.com/art.jpg"))
        XCTAssertEqual(podcast.episodes.map(\.title), ["Episode 1", "Episode 2"])
    }

    func testWithoutEpisodeLimitParserReturnsEveryEpisode() {
        let result = RSSFeedParser().parse(
            Data(Self.fiveItemFeed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result else { return XCTFail("Expected success") }
        XCTAssertEqual(podcast.episodes.count, 5)
    }

    func testEpisodeLimitAboveItemCountReturnsEveryEpisode() {
        let result = RSSFeedParser(episodeLimit: 50).parse(
            Data(Self.fiveItemFeed.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )

        guard case .success(let podcast) = result else { return XCTFail("Expected success") }
        XCTAssertEqual(podcast.episodes.count, 5)
    }

    private static let fiveItemFeed: String = {
        let items = (1...5).map { index in
            """
            <item><title>Episode \(index)</title><guid>ep-\(index)</guid>
            <enclosure url="https://example.com/\(index).mp3" type="audio/mpeg" length="1"/></item>
            """
        }.joined(separator: "\n")
        return """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <title>Capped Show</title><itunes:image href="https://example.com/art.jpg"/>
        \(items)
        </channel></rss>
        """
    }()

    func testParserRejectsMalformedXML() {
        XCTAssertEqual(
            RSSFeedParser().parse(Data("<rss><channel>".utf8), requestedURL: URL(string: "https://example.com/feed.xml")!),
            .failure(.invalidFeed)
        )
    }

    func testParserRejectsDuplicateGUIDs() {
        XCTAssertEqual(
            RSSFeedParser().parse(Data(duplicateGUIDFeed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!),
            .failure(.invalidFeed)
        )
    }

    func testParserUsesEnclosureURLAsFeedScopedGUIDWhenGUIDIsMissing() {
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
        XCTAssertNotEqual(
            episode.id(for: feedID),
            episode.id(for: FeedID(rawValue: "other-feed")),
            "The same GUID in another feed must be a different episode."
        )
    }

    func testParserMapsITunesEpisodeType() {
        let items = [
            ("full", "<itunes:episodeType>full</itunes:episodeType>"),
            ("trailer", "<itunes:episodeType> Trailer </itunes:episodeType>"),
            ("bonus", "<itunes:episodeType>BONUS</itunes:episodeType>"),
            ("junk", "<itunes:episodeType>teaser</itunes:episodeType>"),
            ("empty", "<itunes:episodeType/>"),
            ("absent", ""),
        ].map { name, element in
            "<item><title>\(name)</title><guid>\(name)</guid>\(element)"
                + "<enclosure url=\"https://example.com/\(name).mp3\"/></item>"
        }.joined()
        let feed = """
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
        <channel><title>Show</title>\(items)</channel></rss>
        """
        guard case .success(let podcast) = RSSFeedParser().parse(
            Data(feed.utf8), requestedURL: URL(string: "https://example.com/feed.xml")!
        ) else { return XCTFail("Expected valid feed") }
        let types = Dictionary(uniqueKeysWithValues: podcast.episodes.map { ($0.guid, $0.episodeType) })
        XCTAssertEqual(types["full"] ?? nil, EpisodeType.full)
        XCTAssertEqual(types["trailer"] ?? nil, EpisodeType.trailer)
        XCTAssertEqual(types["bonus"] ?? nil, EpisodeType.bonus)
        XCTAssertNil(types["junk"] ?? nil)
        XCTAssertNil(types["empty"] ?? nil)
        XCTAssertNil(types["absent"] ?? nil)
        XCTAssertEqual(types.count, 6)
    }

    func testEpisodeDecodesLegacyPayloadWithoutEpisodeType() throws {
        let json = #"{"guid":"g","title":"T","enclosureURL":"https://example.com/a.mp3"}"#
        let episode = try JSONDecoder().decode(Episode.self, from: Data(json.utf8))
        XCTAssertNil(episode.episodeType)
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
}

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

private let duplicateGUIDFeed = """
<rss version="2.0"><channel><title>Show</title><item><title>One</title><guid>shared</guid><enclosure url="https://example.com/one.mp3"/></item><item><title>Two</title><guid>shared</guid><enclosure url="https://example.com/two.mp3"/></item></channel></rss>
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
