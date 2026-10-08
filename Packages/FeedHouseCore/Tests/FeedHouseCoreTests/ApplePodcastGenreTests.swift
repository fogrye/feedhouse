import XCTest
@testable import FeedHouseCore

final class ApplePodcastGenreTests: XCTestCase {
    func testApplePodcastGenreResolvesFeedAndDirectoryCategories() {
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Technology"))?.id, 1318)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Daily News"))?.id, 1489)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Physics", parent: "Science"))?.id, 1533)
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "Hobbies", parent: "Leisure"))?.name, "Leisure")
        XCTAssertEqual(ApplePodcastGenre(category: PodcastCategory(name: "games & hobbies"))?.id, 1502)
        XCTAssertNil(ApplePodcastGenre(category: PodcastCategory(name: "Podcasts")))
    }
}
