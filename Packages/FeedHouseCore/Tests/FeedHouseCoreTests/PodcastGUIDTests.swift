import Foundation
import Testing
@testable import FeedHouseCore

struct PodcastGUIDTests {
    @Test func derivesTheSpecificationsExampleGUID() {
        // The example in the Podcasting 2.0 specification for <podcast:guid>.
        let url = URL(string: "https://mp3s.nashownotes.com/pc20rss.xml")!
        #expect(PodcastGUID.derived(from: url) == "917393e3-1b1e-5cef-ace4-edaa54e1f810")
    }

    @Test func derivationIgnoresSchemeAndTrailingSlashes() {
        let https = PodcastGUID.derived(from: URL(string: "https://example.com/feed/")!)
        let http = PodcastGUID.derived(from: URL(string: "http://example.com/feed")!)
        #expect(https == http)
    }

    @Test func parserReadsTheDeclaredGUIDAndFallsBackToTheDerivedOne() throws {
        let url = URL(string: "https://example.com/feed.xml")!
        let declared = try RSSFeedParser().parse(feed(guid: "  0D2C5E0A-1111-5222-8333-444455556666 "), requestedURL: url).get()
        #expect(declared.declaredGUID == "0d2c5e0a-1111-5222-8333-444455556666")
        #expect(declared.guid == "0d2c5e0a-1111-5222-8333-444455556666")

        let undeclared = try RSSFeedParser().parse(feed(guid: nil), requestedURL: url).get()
        #expect(undeclared.declaredGUID == nil)
        #expect(undeclared.guid == PodcastGUID.derived(from: url))
    }

    @Test func declaredGUIDSurvivesCoding() throws {
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Show", declaredGUID: "abc", episodes: []
        )
        let decoded = try JSONDecoder().decode(Podcast.self, from: JSONEncoder().encode(podcast))
        #expect(decoded.declaredGUID == "abc")
    }

    private func feed(guid: String?) -> Data {
        let guidElement = guid.map { "<podcast:guid>\($0)</podcast:guid>" } ?? ""
        return Data("""
        <rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0">
        <channel><title>Show</title>\(guidElement)
        <item><title>One</title><guid>one</guid><enclosure url="https://example.com/one.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8)
    }
}
