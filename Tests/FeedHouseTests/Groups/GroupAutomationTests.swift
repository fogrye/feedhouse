import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Group settings that act outside Up Next. (What a group does inside Up Next is UpNextSourcesTests.)
final class GroupAutomationTests: XCTestCase {
    @MainActor
    func testKeptFeedsAreThoseOfFollowedPodcastsInGroupsThatKeepThemOnWatch() {
        func stored(_ slug: String) -> StoredPodcast {
            let url = URL(string: "https://example.com/\(slug).xml")!
            return StoredPodcast(
                feedID: FeedID(rawValue: url.absoluteString), requestedURL: url, effectiveURL: url, title: slug,
                author: nil, description: nil, artworkURL: nil, websiteURL: nil, categories: [], copyright: nil,
                podcastGUID: "guid-\(slug)"
            )
        }
        let podcasts = [stored("b"), stored("a"), stored("c")]
        let keeping = PodcastGroup(name: "Keep", podcastGUIDs: ["guid-b", "guid-a", "guid-gone"], keepsOnWatch: true)
        let other = PodcastGroup(name: "Other", podcastGUIDs: ["guid-c"])

        XCTAssertEqual(
            GroupAutomation.keptFeedIDs(groups: [keeping, other], podcasts: podcasts).map(\.rawValue),
            ["https://example.com/a.xml", "https://example.com/b.xml"]
        )
        XCTAssertTrue(GroupAutomation.keptFeedIDs(groups: [other], podcasts: podcasts).isEmpty)
        XCTAssertTrue(GroupAutomation.keptFeedIDs(groups: [], podcasts: podcasts).isEmpty)
    }
}
