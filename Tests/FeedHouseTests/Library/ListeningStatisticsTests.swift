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

    /// Plays `seconds` of the given feed, one second of media per second of uptime, then advances the wall clock.
    @MainActor
    private final class Playthrough {
        var uptime: TimeInterval = 0
        var now = Date(timeIntervalSince1970: 1_000_000)
        var position: TimeInterval = 0
        let statistics: ListeningStatistics

        init(fileURL: URL? = nil, group: @escaping @MainActor () -> UUID? = { nil }) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            var clock: () -> TimeInterval = { 0 }
            var today: () -> Date = { Date() }
            statistics = ListeningStatistics(fileURL: fileURL, clock: { clock() }, today: { today() }, calendar: calendar)
            statistics.playingGroupID = group
            clock = { [unowned self] in uptime }
            today = { [unowned self] in now }
        }

        func start(_ feed: FeedID) {
            position = 0
            statistics.begin(feedID: feed, position: 0)
            statistics.observe(position: 0, playing: true, rate: 1)
        }

        func listen(_ seconds: TimeInterval) {
            uptime += seconds
            now = now.addingTimeInterval(seconds)
            position += seconds
            statistics.observe(position: position, playing: true, rate: 1)
        }

        func idle(_ seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
            uptime += seconds
            statistics.observe(position: position, playing: false, rate: 1)
            statistics.observe(position: position, playing: true, rate: 1)
        }
    }

    func testSessionsExtendWithinFiveMinutesAndSplitAfterALongerGap() {
        let run = Playthrough()
        run.start(FeedID(rawValue: "a"))
        run.listen(90)
        run.idle(240)
        run.listen(30)
        XCTAssertEqual(run.statistics.counters.sessions.count, 1)
        XCTAssertEqual(run.statistics.counters.sessions[0].seconds, 120)

        run.idle(400)
        run.listen(80)
        XCTAssertEqual(run.statistics.counters.sessions.map(\.seconds), [120, 80])
    }

    func testSessionSplitsWhenTheFeedOrGroupChanges() {
        let group = UUID()
        var playingGroup: UUID?
        let run = Playthrough(group: { playingGroup })
        run.start(FeedID(rawValue: "a"))
        run.listen(100)
        playingGroup = group
        run.listen(100)
        run.start(FeedID(rawValue: "b"))
        run.listen(100)

        let sessions = run.statistics.counters.sessions
        XCTAssertEqual(sessions.map(\.feedID), ["a", "a", "b"])
        XCTAssertEqual(sessions.map(\.groupID), [nil, group.uuidString, group.uuidString])
    }

    func testShortPreviousSessionIsDroppedWhenANewOneStarts() {
        let run = Playthrough()
        run.start(FeedID(rawValue: "a"))
        run.listen(30)
        run.start(FeedID(rawValue: "b"))
        run.listen(90)
        run.start(FeedID(rawValue: "c"))
        run.listen(20)

        XCTAssertEqual(run.statistics.counters.sessions.map(\.feedID), ["b", "c"])
    }

    func testGroupSecondsLandUnderThePlayingGroupOnly() {
        let group = UUID()
        var playingGroup: UUID? = group
        let run = Playthrough(group: { playingGroup })
        run.start(FeedID(rawValue: "a"))
        run.listen(40)
        playingGroup = nil
        run.listen(15)

        let day = ListeningStatistics.dayKey(run.now, calendar: {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            return calendar
        }())
        XCTAssertEqual(run.statistics.counters.groupSecondsByDay[day], [group.uuidString: 40])
        XCTAssertEqual(run.statistics.counters.secondsByDay[day]?["a"], 55)
    }

    func testFileWithOnlySecondsByDayStillDecodes() throws {
        let json = #"{"secondsByDay":{"2026-10-01":{"feed":125}}}"#
        let counters = try JSONDecoder().decode(ListeningStatistics.Counters.self, from: Data(json.utf8))
        XCTAssertEqual(counters.secondsByDay, ["2026-10-01": ["feed": 125]])
        XCTAssertTrue(counters.groupSecondsByDay.isEmpty)
        XCTAssertTrue(counters.completions.isEmpty)
        XCTAssertTrue(counters.sessions.isEmpty)
    }

    func testRevisionIncreasesOnlyWhenAFlushWroteSeconds() {
        let run = Playthrough()
        run.start(FeedID(rawValue: "a"))
        let initial = run.statistics.revision
        run.statistics.flush()
        XCTAssertEqual(run.statistics.revision, initial)

        run.listen(4)
        XCTAssertEqual(run.statistics.revision, initial)
        run.statistics.flush()
        XCTAssertGreaterThan(run.statistics.revision, initial)
        let flushed = run.statistics.revision
        run.statistics.flush()
        XCTAssertEqual(run.statistics.revision, flushed)

        run.statistics.recordCompletion(feedID: FeedID(rawValue: "a"))
        XCTAssertGreaterThan(run.statistics.revision, flushed)
    }

    func testCompletionTakesItsGroupFromTheFeedsLatestSession() {
        let first = UUID()
        var playingGroup: UUID? = first
        let run = Playthrough(group: { playingGroup })
        run.start(FeedID(rawValue: "a"))
        run.listen(100)
        // Auto-advance has already moved the planner on to an episode of another group.
        playingGroup = UUID()
        run.statistics.recordCompletion(feedID: FeedID(rawValue: "a"))
        run.statistics.recordCompletion(feedID: FeedID(rawValue: "unlistened"))

        XCTAssertEqual(run.statistics.counters.completions.map(\.groupID), [first.uuidString, nil])
    }

    func testBucketFlushLeavesTheSessionsFileAloneUntilABoundary() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent(ListeningStatistics.fileName)
        let sessionsURL = ListeningStatistics.sessionsURL(besides: fileURL)
        let run = Playthrough(fileURL: fileURL)

        run.start(FeedID(rawValue: "a"))
        run.listen(4)
        // A new session was appended: that is a boundary.
        let atBoundary = try Data(contentsOf: sessionsURL)

        run.listen(8)
        let buckets = try JSONDecoder().decode(ListeningStatistics.Counters.self, from: Data(contentsOf: fileURL))
        XCTAssertEqual(buckets.secondsByDay.values.first?["a"], 12)
        XCTAssertTrue(buckets.sessions.isEmpty)
        XCTAssertEqual(try Data(contentsOf: sessionsURL), atBoundary)

        run.statistics.flush()
        XCTAssertNotEqual(try Data(contentsOf: sessionsURL), atBoundary)
        let reopened = ListeningStatistics(fileURL: fileURL)
        XCTAssertEqual(reopened.counters, run.statistics.counters)
        XCTAssertEqual(reopened.counters.sessions.first?.seconds, 12)
    }

    func testPreSplitFileWithSessionsIsMigratedToTheSessionsFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent(ListeningStatistics.fileName)
        let sessionsURL = ListeningStatistics.sessionsURL(besides: fileURL)
        let start = Date(timeIntervalSince1970: 5_000)
        let session = ListeningStatistics.Session(
            start: start, end: start.addingTimeInterval(90), feedID: "old", groupID: nil, seconds: 90
        )
        let completion = ListeningStatistics.Completion(date: start, feedID: "old", groupID: nil)
        let legacy = ListeningStatistics.Counters(
            secondsByDay: ["2026-10-01": ["old": 90]], completions: [completion], sessions: [session]
        )
        try JSONEncoder().encode(legacy).write(to: fileURL)

        let migrated = ListeningStatistics(fileURL: fileURL)
        XCTAssertEqual(migrated.counters, legacy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionsURL.path))

        // A bucket-only file (what the next flush writes) loses nothing.
        try Data(#"{"secondsByDay":{"2026-10-01":{"old":90}}}"#.utf8).write(to: fileURL)
        XCTAssertEqual(ListeningStatistics(fileURL: fileURL).counters, legacy)
    }

    func testFailedMigrationKeepsSessionsInTheStatisticsFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent(ListeningStatistics.fileName)
        let sessionsURL = ListeningStatistics.sessionsURL(besides: fileURL)
        let start = Date(timeIntervalSince1970: 5_000)
        let old = ListeningStatistics.Session(
            start: start, end: start.addingTimeInterval(90), feedID: "old", groupID: nil, seconds: 90
        )
        try JSONEncoder().encode(ListeningStatistics.Counters(sessions: [old])).write(to: fileURL)
        // A directory where the sessions file belongs makes every write to it fail.
        try FileManager.default.createDirectory(at: sessionsURL, withIntermediateDirectories: true)

        var uptime: TimeInterval = 0
        let statistics = ListeningStatistics(fileURL: fileURL, clock: { uptime })
        statistics.begin(feedID: FeedID(rawValue: "new"), position: 0)
        statistics.observe(position: 0, playing: true, rate: 1)
        uptime += 12
        statistics.observe(position: 12, playing: true, rate: 1)

        try FileManager.default.removeItem(at: sessionsURL)
        let reopened = ListeningStatistics(fileURL: fileURL)
        XCTAssertEqual(reopened.counters.sessions.first, old)
        XCTAssertEqual(reopened.secondsListened(to: FeedID(rawValue: "new")), 12)
    }

    func testNewerSessionsInTheStatisticsFileWinOverAStaleSessionsFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent(ListeningStatistics.fileName)
        let sessionsURL = ListeningStatistics.sessionsURL(besides: fileURL)
        let start = Date(timeIntervalSince1970: 5_000)
        func session(_ feed: String, at offset: TimeInterval) -> ListeningStatistics.Session {
            ListeningStatistics.Session(
                start: start.addingTimeInterval(offset), end: start.addingTimeInterval(offset + 90),
                feedID: feed, groupID: nil, seconds: 90
            )
        }
        let stale = session("stale", at: 0)
        let newer = [stale, session("newer", at: 1_000)]
        // What a failed sessions write leaves behind: the old sessions file and full counters in the other.
        try JSONEncoder().encode(ListeningStatistics.Counters(sessions: newer)).write(to: fileURL)
        try Data(#"{"sessions":"#.utf8 + JSONEncoder().encode([stale]) + Data(#","completions":[]}"#.utf8))
            .write(to: sessionsURL)

        let reopened = ListeningStatistics(fileURL: fileURL)
        XCTAssertEqual(reopened.counters.sessions, newer)

        // The sessions file was rewritten, so a bucket-only file now loses nothing.
        try Data(#"{"secondsByDay":{}}"#.utf8).write(to: fileURL)
        XCTAssertEqual(ListeningStatistics(fileURL: fileURL).counters.sessions, newer)
    }
}
