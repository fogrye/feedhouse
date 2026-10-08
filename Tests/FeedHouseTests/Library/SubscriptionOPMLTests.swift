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
