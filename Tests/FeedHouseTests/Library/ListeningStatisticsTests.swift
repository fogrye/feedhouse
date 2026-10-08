import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

@MainActor
final class ListeningStatisticsTests: XCTestCase {
    func testTracksElapsedTimePerFeedAtPlaybackSpeedAndRestoresCounters() throws {
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        var uptime: TimeInterval = 100
        let first = FeedID(rawValue: "first")
        let second = FeedID(rawValue: "second")
        let statistics = ListeningStatistics(fileURL: fileURL, clock: { uptime })

        statistics.begin(feedID: first, position: 20)
        statistics.observe(position: 20, playing: true, rate: 2)
        uptime += 4
        statistics.observe(position: 28, playing: true, rate: 2)
        statistics.suspendForSeek()
        statistics.observe(position: 80, playing: true, rate: 2)
        uptime += 2
        statistics.observe(position: 84, playing: false, rate: 2)
        statistics.begin(feedID: second, position: 0)
        statistics.observe(position: 0, playing: true, rate: 1)
        uptime += 3
        statistics.observe(position: 3, playing: false, rate: 1)
        statistics.flush()

        let restored = ListeningStatistics(fileURL: fileURL)
        XCTAssertEqual(restored.secondsListened(to: first), 6)
        XCTAssertEqual(restored.secondsListened(to: second), 3)
    }

    func testBucketsListeningByLocalDay() {
        var uptime: TimeInterval = 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var now = Date(timeIntervalSince1970: 86_400 - 10)
        let feed = FeedID(rawValue: "feed")
        let statistics = ListeningStatistics(clock: { uptime }, today: { now }, calendar: calendar)

        statistics.begin(feedID: feed, position: 0)
        statistics.observe(position: 0, playing: true, rate: 1)
        uptime += 5
        statistics.observe(position: 5, playing: true, rate: 1)
        now = Date(timeIntervalSince1970: 86_400 + 10)
        uptime += 7
        statistics.observe(position: 12, playing: true, rate: 1)

        XCTAssertEqual(statistics.counters.secondsByDay["1970-01-01"]?["feed"], 5)
        XCTAssertEqual(statistics.counters.secondsByDay["1970-01-02"]?["feed"], 7)
        XCTAssertEqual(statistics.secondsListened(to: feed), 12)
    }
}
