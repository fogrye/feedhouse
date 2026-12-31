import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class SubscriptionOPMLTests: XCTestCase {
    func testExportProducesImportableRSSOutlinesWithOriginalFeedURLs() throws {
        let podcasts = [
            StoredPodcast(
                feedID: FeedID(rawValue: "first"),
                requestedURL: URL(string: "https://example.com/feed?one=1&two=2")!,
                effectiveURL: URL(string: "https://cdn.example.com/redirected")!,
                title: "News & <Notes> \"Daily\"", author: nil, description: nil,
                artworkURL: nil, websiteURL: nil, categories: [], copyright: nil
            ),
            StoredPodcast(
                feedID: FeedID(rawValue: "second"),
                requestedURL: URL(string: "https://example.org/rss")!,
                effectiveURL: URL(string: "https://example.org/rss")!,
                title: "Another show", author: nil, description: nil,
                artworkURL: nil, websiteURL: nil, categories: [], copyright: nil
            )
        ]
        let parserDelegate = OutlineCollector()
        let parser = XMLParser(data: SubscriptionOPML(podcasts: podcasts).data())
        parser.delegate = parserDelegate

        XCTAssertTrue(parser.parse(), parser.parserError?.localizedDescription ?? "Invalid XML")
        XCTAssertEqual(parserDelegate.opmlVersion, "2.0")
        XCTAssertEqual(parserDelegate.outlines, [
            ["type": "rss", "text": podcasts[0].title,
             "xmlUrl": podcasts[0].requestedURL.absoluteString],
            ["type": "rss", "text": podcasts[1].title,
             "xmlUrl": podcasts[1].requestedURL.absoluteString]
        ])
    }

    /// A proxied address carries the account's token, and OPML files are made to be passed on.
    func testExportNeverContainsAProxyAddressAndLeavesOutShowsOnlyTheProxyHas() throws {
        func proxied(_ original: String) -> URL {
            let encoded = Data(original.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return URL(string: "https://proxy.example/u/s3cret-token/feed/\(encoded).xml")!
        }
        func podcast(_ title: String, _ requested: URL, _ effective: URL? = nil) -> StoredPodcast {
            StoredPodcast(
                feedID: FeedID(rawValue: title), requestedURL: requested, effectiveURL: effective ?? requested,
                title: title, author: nil, description: nil, artworkURL: nil, websiteURL: nil, categories: [],
                copyright: nil
            )
        }
        let sourced = StoredPodcast(
            feedID: FeedID(rawValue: "Sourced"), requestedURL: proxied("https://videos.example.com/channel/1"),
            effectiveURL: proxied("https://videos.example.com/channel/1"), title: "Sourced", author: nil,
            description: nil, artworkURL: nil, websiteURL: nil, categories: [], copyright: nil, provider: "videos"
        )
        let plain = URL(string: "https://example.org/rss")!
        let export = SubscriptionOPML(podcasts: [
            podcast("Plain", plain),
            podcast("Switched", plain, proxied("https://example.org/rss")),
            podcast("Proxied", proxied("https://example.com/feed?a=1&b=2")),
            podcast("Unreadable", URL(string: "https://proxy.example/u/s3cret-token/feed/!!.xml")!),
            sourced
        ])
        let text = String(decoding: export.data(), as: UTF8.self)
        XCTAssertFalse(text.contains("/u/"))
        XCTAssertFalse(text.contains("s3cret-token"))

        let collector = OutlineCollector()
        let parser = XMLParser(data: export.data())
        parser.delegate = collector
        XCTAssertTrue(parser.parse())
        XCTAssertEqual(collector.outlines.map { $0["xmlUrl"] }, [
            "https://example.org/rss", "https://example.org/rss", "https://example.com/feed?a=1&b=2"
        ])
        XCTAssertEqual(export.leftOutCount, 2)
    }

    @MainActor
    func testTheSharedDiagnosticsLogHidesProxyAddresses() {
        let log = DiagnosticsLog(fileURL: nil)
        let url = URL(string: "https://proxy.example/u/s3cret-token/r/7/transcript.json")!
        log.append(.transcripts, "Transcript failed: \(URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url]))")
        XCTAssertFalse(log.exportText.contains("s3cret-token"))
        XCTAssertTrue(log.exportText.contains("Transcript failed"))
    }

    private final class OutlineCollector: NSObject, XMLParserDelegate {
        var opmlVersion: String?
        var outlines: [[String: String]] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String,
            namespaceURI: String?, qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            if elementName == "opml" { opmlVersion = attributeDict["version"] }
            if elementName == "outline" { outlines.append(attributeDict) }
        }
    }
}
