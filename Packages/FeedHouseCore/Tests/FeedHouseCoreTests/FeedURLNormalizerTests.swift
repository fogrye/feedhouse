import Foundation
import XCTest
@testable import FeedHouseCore

final class FeedURLNormalizerTests: XCTestCase {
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
}
