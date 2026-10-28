import FeedHouseCore
import XCTest
@testable import FeedHouse

final class GroupFormatTests: XCTestCase {
    func testDurations() {
        XCTAssertEqual(GroupFormat.duration(2 * 3_600 + 8 * 60), "2 h 8 m")
        XCTAssertEqual(GroupFormat.duration(48 * 60), "48 m")
        XCTAssertEqual(GroupFormat.duration(3_600), "1 h")
        XCTAssertEqual(GroupFormat.duration(3_600 + 20), "1 h")
        XCTAssertEqual(GroupFormat.duration(0), "0 m")
    }

    func testCounts() {
        XCTAssertEqual(GroupFormat.summary(count: 3, duration: 7_680), "3 ep · 2 h 8 m")
        XCTAssertEqual(GroupFormat.summary(count: 3, duration: 7_680, long: true), "3 episodes · 2 h 8 m")
        XCTAssertEqual(GroupFormat.summary(count: 1, duration: nil, long: true), "1 episode")
        XCTAssertEqual(GroupFormat.episodeCount(2), "2 ep")
    }

    func testPlanSentence() {
        XCTAssertEqual(
            GroupFormat.planSentence(groupNames: ["Tech News", "Interviews"], afterPlan: .playEverythingElse),
            "Tech News, then Interviews, then everything else"
        )
        XCTAssertEqual(
            GroupFormat.planSentence(groupNames: ["Tech News", "Interviews"], afterPlan: .stop),
            "Tech News, then Interviews, then stop"
        )
    }

    func testPlanSentenceWithOneGroupAndStop() {
        XCTAssertEqual(GroupFormat.planSentence(groupNames: ["Tech News"], afterPlan: .stop), "Tech News, then stop")
    }

    func testCaughtUpSentence() {
        XCTAssertEqual(GroupFormat.caughtUpSentence(groupNames: ["Tech News"]), "Tech News is caught up")
        XCTAssertEqual(
            GroupFormat.caughtUpSentence(groupNames: ["Tech News", "Interviews"]),
            "Tech News and Interviews are caught up"
        )
        XCTAssertEqual(GroupFormat.caughtUpSentence(groupNames: ["A", "B", "C"]), "A, B and C are caught up")
    }

    func testOrdinals() {
        XCTAssertEqual([1, 2, 3, 4, 11, 12, 13, 21, 22].map(GroupFormat.ordinal),
                       ["1st", "2nd", "3rd", "4th", "11th", "12th", "13th", "21st", "22nd"])
    }

    func testRuleLabels() {
        XCTAssertEqual(GroupFormat.label(.newestFirst as GroupEpisodeOrder), "Newest first")
        XCTAssertEqual(GroupFormat.label(.oldestFirst as GroupEpisodeOrder), "Oldest first")
        XCTAssertEqual(GroupFormat.label(.onePerPodcast as GroupRotation), "One per podcast")
        XCTAssertEqual(GroupFormat.label(.byReleaseDate as GroupRotation), "By release date")
        XCTAssertEqual(GroupFormat.label(.podcastByPodcast as GroupRotation), "Podcast by podcast")
        XCTAssertEqual(GroupFormat.label(.skip as GroupPlayedEpisodes), "Skip")
        XCTAssertEqual(GroupFormat.label(.include as GroupPlayedEpisodes), "Include")
    }
}
