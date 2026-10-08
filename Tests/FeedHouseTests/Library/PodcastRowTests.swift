import XCTest
@testable import FeedHouse

final class PodcastRowTests: XCTestCase {
    func testNewEpisodeBadgeCapsAfterNinetyNine() {
        XCTAssertEqual(PodcastRow.badgeLabel(for: 1), "1 new")
        XCTAssertEqual(PodcastRow.badgeLabel(for: 99), "99 new")
        XCTAssertEqual(PodcastRow.badgeLabel(for: 100), "99+ new")
        XCTAssertEqual(PodcastRow.cappedCount(104), "99+")
    }
}
