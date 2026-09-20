import Foundation
import XCTest
import PodKnotCore

final class ValueModelTests: XCTestCase {
    func testFeedAndEpisodeIdentityAreStable() {
        let feedID = FeedID(rawValue: "feed-1")
        var feed = (
            id: feedID,
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://cdn.example.com/feed.xml")!
        )

        feed.effectiveURL = URL(string: "https://redirect.example.com/feed.xml")!
        XCTAssertEqual(feed.id, feedID)
        XCTAssertNotEqual(feed.requestedURL, feed.effectiveURL)

        let secondFeedID = FeedID(rawValue: "feed-2")
        let firstEpisode = EpisodeID(feedID: feedID, guid: "shared-guid")
        let secondEpisode = EpisodeID(feedID: secondFeedID, guid: "shared-guid")
        XCTAssertNotEqual(firstEpisode, secondEpisode)
    }
}
