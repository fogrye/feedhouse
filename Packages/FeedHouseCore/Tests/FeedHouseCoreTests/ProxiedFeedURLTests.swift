import Foundation
import Testing
@testable import FeedHouseCore

struct ProxiedFeedURLTests {
    @Test func portableAddressesAreThePublishersOwn() {
        let feed = "https://a.example/f.xml"
        #expect(ProxiedFeedURL.portable(proxied(feed)) == URL(string: feed))
        #expect(ProxiedFeedURL.portable(URL(string: feed)!) == URL(string: feed))
        #expect(ProxiedFeedURL.portable(proxied("https://www.youtube.com/channel/UC1")) == nil)
        #expect(ProxiedFeedURL.portable(proxied("https://www.youtube.com/feeds/videos.xml?channel_id=UC1")) != nil)
        #expect(ProxiedFeedURL.portable(URL(string: "https://p.example/u/t/feed/!!!.xml")!) == nil)
    }

    @Test func addressesOfAnotherAccountTakeTheFeedsOrNone() {
        let audio = URL(string: "https://old.example/u/old/audio/aHR0cHM6Ly95LmV4YW1wbGUvdg.m4a")!
        let feed = URL(string: "https://new.example/base/u/new/feed/aHR0cHM.xml")!
        #expect(ProxiedFeedURL.rebased(audio, onto: feed)
            == URL(string: "https://new.example/base/u/new/audio/aHR0cHM6Ly95LmV4YW1wbGUvdg.m4a"))
        #expect(ProxiedFeedURL.rebased(audio, onto: URL(string: "https://a.example/f.xml")!) == nil)
        let plain = URL(string: "https://cdn.example/e.mp3")!
        #expect(ProxiedFeedURL.rebased(plain, onto: feed) == plain)
        #expect(ProxiedFeedURL.originalAudio(of: audio) == URL(string: "https://y.example/v"))
    }

    @Test func redactionRemovesTheTokenFromEveryProxyAddress() {
        let text = """
        failed: Error Code=-1001 {NSErrorFailingURLStringKey=https://p.example/u/s3cr-et_1/r/12/transcript.json?v=2, \
        NSErrorFailingURLKey="https://p.example/u/s3cr-et_1/feed/aHR0cHM.xml"} https://p.example/u/s3cr-et_1/audio/b.m4a
        """
        let redacted = ProxiedFeedURL.redacted(text)
        #expect(!redacted.contains("s3cr-et_1"))
        #expect(!redacted.contains("aHR0cHM"))
        #expect(redacted.contains("https://p.example/u/…"))
        #expect(redacted.contains("Code=-1001"))
        let plain = "https://a.example/u/alice/show.xml and 3 new"
        #expect(ProxiedFeedURL.redacted(plain) == plain)
        #expect(ProxiedFeedURL.carriesToken(URL(string: "https://p.example/u/t/audio/x.m4a")!))
        #expect(!ProxiedFeedURL.carriesToken(URL(string: "https://a.example/u/alice/show.xml")!))
    }
    /// What the proxy does: `base64.urlsafe_b64encode(url).rstrip(b"=")`.
    private func proxied(_ original: String, base: String = "https://proxy.example.com", token: String = "tok_en-1") -> URL {
        let encoded = Data(original.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "\(base)/u/\(token)/feed/\(encoded).xml")!
    }

    @Test func decodesUnpaddedBase64URLOfEveryPaddingLength() {
        for original in ["https://a.example/f?x=1&y=~", "https://a.example/fe", "https://a.example/fee", "http://a.example/feed.xml"] {
            #expect(ProxiedFeedURL.original(of: proxied(original)) == URL(string: original))
        }
    }

    @Test func decodesCharactersThatEncodeToURLSafeAlphabet() {
        // Three '?' bytes encode to "Pz8/" in standard base64, which needs the URL-safe '_'.
        let original = "https://a.example/f?q=???"
        #expect(proxied(original).absoluteString.contains("_"))
        #expect(ProxiedFeedURL.original(of: proxied(original)) == URL(string: original))
    }

    @Test func proxyPathBaseMayHavePrefix() {
        let url = proxied("https://a.example/f.xml", base: "https://host.example/prefix/sub")
        #expect(ProxiedFeedURL.original(of: url) == URL(string: "https://a.example/f.xml"))
    }

    @Test func rejectsGarbageInvalidUTF8AndNonHTTP() {
        #expect(ProxiedFeedURL.original(of: URL(string: "https://p.example/u/t/feed/!!!.xml")!) == nil)
        #expect(ProxiedFeedURL.original(of: URL(string: "https://p.example/u/t/feed/a.xml")!) == nil)
        // 0xFF 0xFE is not UTF-8.
        #expect(ProxiedFeedURL.original(of: URL(string: "https://p.example/u/t/feed/__4.xml")!) == nil)
        #expect(ProxiedFeedURL.original(of: proxied("ftp://a.example/f.xml")) == nil)
        #expect(ProxiedFeedURL.original(of: proxied("not a url")) == nil)
    }

    @Test func unrelatedURLsAreNotProxied() {
        for text in ["https://example.com/feed.xml", "https://p.example/u/t/feed/aHR0cHM6Ly9hLmV4YW1wbGUv.rss",
                     "https://p.example/x/t/feed/aHR0cHM6Ly9hLmV4YW1wbGUv.xml", "https://p.example/u//feed/aHR0cHM6Ly9hLmV4YW1wbGUv.xml"] {
            #expect(ProxiedFeedURL.original(of: URL(string: text)!) == nil)
        }
    }
}
