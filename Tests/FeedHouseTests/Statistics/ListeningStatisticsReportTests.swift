import FeedHouseCore
import Foundation
import XCTest
@testable import FeedHouse

@MainActor
final class ListeningStatisticsReportTests: XCTestCase {
    private typealias Counters = ListeningStatistics.Counters

    private let podcastA = FeedID(rawValue: "feed-a")
    private let podcastB = FeedID(rawValue: "feed-b")
    private let groupID = UUID()

    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.firstWeekday = 2
        return calendar
    }()

    // MARK: Helpers

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, calendar: Calendar? = nil) -> Date {
        let calendar = calendar ?? self.calendar
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func add(
        _ counters: inout Counters, _ day: Date, seconds: Double, feed: FeedID? = nil,
        group: UUID? = nil, calendar: Calendar? = nil
    ) {
        let key = ListeningStatistics.dayKey(day, calendar: calendar ?? self.calendar)
        counters.secondsByDay[key, default: [:]][(feed ?? podcastA).rawValue, default: 0] += seconds
        if let group { counters.groupSecondsByDay[key, default: [:]][group.uuidString, default: 0] += seconds }
    }

    private func report(
        _ counters: Counters, _ period: StatisticsPeriod, scope: StatisticsScope = .all, now: Date,
        calendar: Calendar? = nil
    ) -> ListeningStatisticsReport {
        ListeningStatisticsReport(
            counters: counters, period: period, scope: scope, now: now, calendar: calendar ?? self.calendar)
    }

    private func session(
        _ start: Date, seconds: Double, feed: FeedID? = nil, group: UUID? = nil
    ) -> ListeningStatistics.Session {
        ListeningStatistics.Session(
            start: start, end: start.addingTimeInterval(seconds), feedID: (feed ?? podcastA).rawValue,
            groupID: group?.uuidString, seconds: seconds)
    }

    // MARK: Week

    func testWeekStartsOnFirstWeekdayAndOnlyCountsItsSevenDays() {
        var counters = Counters()
        add(&counters, date(2026, 9, 20), seconds: 1_000)  // Sunday before
        add(&counters, date(2026, 9, 21), seconds: 100)
        add(&counters, date(2026, 9, 27), seconds: 300)
        add(&counters, date(2026, 9, 28), seconds: 5_000)  // Monday after
        let result = report(counters, .week, now: date(2026, 9, 23))
        XCTAssertEqual(result.chart.bars.map(\.label), ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"])
        XCTAssertEqual(result.chart.bars.map(\.seconds), [100, 0, 0, 0, 0, 0, 300])
        XCTAssertEqual(result.totalSeconds, 400)
        XCTAssertEqual(result.periodLabel, "Week of 21 September")
        XCTAssertEqual(result.chart.title, "Daily listening")
    }

    func testWeekStartingOnSundayInAnUSCalendar() {
        var us = calendar
        us.locale = Locale(identifier: "en_US")
        us.firstWeekday = 1
        var counters = Counters()
        add(&counters, date(2026, 9, 20, calendar: us), seconds: 500, calendar: us)  // Sunday
        add(&counters, date(2026, 9, 19, calendar: us), seconds: 900, calendar: us)  // Saturday before
        let result = report(counters, .week, now: date(2026, 9, 23, calendar: us), calendar: us)
        XCTAssertEqual(result.chart.bars.count, 7)
        XCTAssertEqual(result.chart.bars.first?.label, "Sun")
        XCTAssertEqual(result.chart.bars.last?.label, "Sat")
        XCTAssertEqual(result.chart.bars.first?.seconds, 500)
        XCTAssertEqual(result.totalSeconds, 500)
    }

    func testWeekAcrossDaylightSavingChangeStillHasSevenBarsWithTheRightKeys() {
        // Clocks go back on Sunday 25 October 2026 in Europe/London; that day has 25 hours.
        var counters = Counters()
        for day in 19...25 { add(&counters, date(2026, 10, day), seconds: Double(day) * 60) }
        add(&counters, date(2026, 10, 26), seconds: 9_999)
        let result = report(counters, .week, now: date(2026, 10, 22))
        XCTAssertEqual(result.chart.bars.count, 7)
        XCTAssertEqual(result.chart.bars.map(\.seconds), (19...25).map { Double($0) * 60 })
        XCTAssertEqual(result.periodLabel, "Week of 19 October")
    }

    // MARK: Month

    func testMonthChartHasOneBarPerDayAndSparseLabels() {
        let october = report(Counters(), .month, now: date(2026, 10, 14))
        XCTAssertEqual(october.chart.bars.count, 31)
        XCTAssertEqual(october.periodLabel, "October 2026")
        let labels = october.chart.bars.map(\.label)
        XCTAssertEqual(labels.filter { !$0.isEmpty }, ["1", "8", "15", "22", "29"])
        XCTAssertEqual(labels[7], "8")
        XCTAssertEqual(labels[1], "")

        let february = report(Counters(), .month, now: date(2026, 2, 10))
        XCTAssertEqual(february.chart.bars.count, 28)
        XCTAssertEqual(february.chart.bars.map(\.label).filter { !$0.isEmpty }, ["1", "8", "15", "22"])
    }

    func testMonthCalloutAndLongestDayUseDayAndMonth() {
        var counters = Counters()
        add(&counters, date(2026, 10, 12), seconds: 3_840)
        add(&counters, date(2026, 10, 3), seconds: 600)
        let result = report(counters, .month, now: date(2026, 10, 14))
        XCTAssertEqual(result.longestDay, "12 October")
        XCTAssertEqual(result.chart.callout, "\(result.longestDay ?? "") · 1 h 04 m")
        XCTAssertEqual(result.chart.bars.filter(\.isHighlighted).map(\.id), [11])
    }

    // MARK: All time

    func testAllTimeChartCoversTwelveMonthsAndLabelsSinceFirstDay() {
        var counters = Counters()
        add(&counters, date(2026, 3, 3), seconds: 40_000)
        add(&counters, date(2026, 3, 20), seconds: 10_700)  // March = 14 h 05 m
        add(&counters, date(2026, 9, 2), seconds: 60)
        add(&counters, date(2025, 8, 30), seconds: 7_200)  // older than twelve months
        let result = report(counters, .allTime, now: date(2026, 9, 23))
        XCTAssertEqual(result.chart.title, "Monthly listening")
        XCTAssertEqual(result.chart.bars.count, 12)
        XCTAssertEqual(result.chart.bars.first?.label, "O")
        XCTAssertEqual(result.chart.bars.last?.label, "S")
        XCTAssertEqual(result.chart.bars[5].seconds, 50_700)
        XCTAssertEqual(result.chart.bars.last?.seconds, 60)
        XCTAssertEqual(result.chart.callout, "Mar · 14 h 05 m")
        XCTAssertEqual(result.periodLabel, "Since 30 August 2025")
        XCTAssertEqual(result.totalSeconds, 57_960)
        XCTAssertEqual(result.longestDay, "3 March 2026")
        XCTAssertNil(result.comparison)
    }

    func testAllTimeWithoutListeningHasNoLabelOrLongestDay() {
        let result = report(Counters(), .allTime, now: date(2026, 9, 23))
        XCTAssertEqual(result.periodLabel, "")
        XCTAssertNil(result.longestDay)
        XCTAssertFalse(result.hasAnyListening)
    }

    // MARK: Comparison

    func testComparisonAgainstTheSameElapsedDaysOfThePreviousWeek() {
        // Now is Wednesday: Monday to Wednesday against the three days from the previous Monday.
        func comparison(current: Double, previous: Double?) -> String? {
            var counters = Counters()
            add(&counters, date(2026, 9, 21), seconds: current)
            if let previous { add(&counters, date(2026, 9, 14), seconds: previous) }
            add(&counters, date(2026, 9, 18), seconds: 50_000)  // later in the previous week, not compared
            add(&counters, date(2026, 9, 25), seconds: 50_000)  // future day, not compared
            return report(counters, .week, now: date(2026, 9, 23)).comparison
        }
        XCTAssertEqual(comparison(current: 1_180, previous: 1_000), "18% more than the week before")
        XCTAssertEqual(comparison(current: 820, previous: 1_000), "18% less than the week before")
        XCTAssertEqual(comparison(current: 1_000, previous: 1_000), "Same as the week before")
        XCTAssertEqual(comparison(current: 1_002, previous: 1_000), "Same as the week before")
        XCTAssertNil(comparison(current: 1_000, previous: nil))
    }

    func testMonthComparisonSaysMonthBefore() {
        var counters = Counters()
        add(&counters, date(2026, 10, 2), seconds: 600)
        add(&counters, date(2026, 9, 2), seconds: 1_000)
        XCTAssertEqual(
            report(counters, .month, now: date(2026, 10, 5)).comparison, "40% less than the month before")
    }

    func testMonthComparisonNeverReadsPastThePreviousMonthsLength() {
        // 31 March against 28-day February: March 1–3 must not be counted as the previous span.
        var march = Counters()
        add(&march, date(2026, 2, 10), seconds: 1_000)
        add(&march, date(2026, 3, 2), seconds: 100)
        add(&march, date(2026, 3, 10), seconds: 1_400)
        XCTAssertEqual(
            report(march, .month, now: date(2026, 3, 31)).comparison, "50% more than the month before")

        // 31 May against 30-day April: May 1 must not be counted as the previous span.
        var may = Counters()
        add(&may, date(2026, 4, 10), seconds: 1_000)
        add(&may, date(2026, 5, 1), seconds: 100)
        add(&may, date(2026, 5, 10), seconds: 400)
        XCTAssertEqual(
            report(may, .month, now: date(2026, 5, 31)).comparison, "50% less than the month before")
    }

    // MARK: Highlight

    func testHighlightIsTheLargestBarAndTheFirstOnTies() {
        var counters = Counters()
        add(&counters, date(2026, 9, 22), seconds: 500)
        add(&counters, date(2026, 9, 24), seconds: 500)
        add(&counters, date(2026, 9, 26), seconds: 300)
        let result = report(counters, .week, now: date(2026, 9, 27))
        XCTAssertEqual(result.chart.bars.filter(\.isHighlighted).map(\.id), [1])
        XCTAssertEqual(result.chart.callout, "Tue · 8 m")
    }

    func testWeekCalloutAndLongestDayUseTheWeekday() {
        var counters = Counters()
        add(&counters, date(2026, 9, 26), seconds: 8_280)
        add(&counters, date(2026, 9, 25), seconds: 3_000)
        let result = report(counters, .week, now: date(2026, 9, 27))
        XCTAssertEqual(result.chart.callout, "Sat · 2 h 18 m")
        XCTAssertEqual(result.longestDay, "Saturday")
        XCTAssertEqual(result.chart.bars[5].accessibilityLabel, "Saturday, 2 hours, 18 minutes")
    }

    func testAllZeroPeriodHasNoHighlightCalloutOrLongestDay() {
        var counters = Counters()
        add(&counters, date(2026, 8, 1), seconds: 100)  // listening exists, but not this week
        let result = report(counters, .week, now: date(2026, 9, 23))
        XCTAssertTrue(result.hasAnyListening)
        XCTAssertEqual(result.totalSeconds, 0)
        XCTAssertTrue(result.chart.bars.allSatisfy { !$0.isHighlighted })
        XCTAssertNil(result.chart.callout)
        XCTAssertNil(result.longestDay)
    }

    func testAllTimeLongestDayAcrossEveryDay() {
        var counters = Counters()
        add(&counters, date(2025, 10, 12), seconds: 9_000)
        add(&counters, date(2026, 5, 1), seconds: 4_000)
        let result = report(counters, .allTime, now: date(2026, 9, 23))
        XCTAssertEqual(result.longestDay, "12 October 2025")
    }

    // MARK: Streak

    func testStreakEndingTodayYesterdayAndBroken() {
        let now = date(2026, 9, 23)
        var endingToday = Counters()
        for day in 21...23 { add(&endingToday, date(2026, 9, day), seconds: 60) }
        XCTAssertEqual(report(endingToday, .week, now: now).currentStreakDays, 3)

        var endingYesterday = Counters()
        for day in 20...22 { add(&endingYesterday, date(2026, 9, day), seconds: 120) }
        XCTAssertEqual(report(endingYesterday, .week, now: now).currentStreakDays, 3)

        var broken = Counters()
        add(&broken, date(2026, 9, 23), seconds: 600)
        add(&broken, date(2026, 9, 21), seconds: 600)
        XCTAssertEqual(report(broken, .week, now: now).currentStreakDays, 1)

        var shortDay = Counters()
        add(&shortDay, date(2026, 9, 23), seconds: 59)
        XCTAssertEqual(report(shortDay, .week, now: now).currentStreakDays, 0)

        var stale = Counters()
        add(&stale, date(2026, 9, 20), seconds: 600)
        XCTAssertEqual(report(stale, .week, now: now).currentStreakDays, 0)
    }

    func testStreakIsOnlyCountedForAllScope() {
        var counters = Counters()
        add(&counters, date(2026, 9, 23), seconds: 600, group: groupID)
        let now = date(2026, 9, 23)
        XCTAssertEqual(report(counters, .week, now: now).currentStreakDays, 1)
        XCTAssertEqual(report(counters, .week, scope: .podcast(podcastA), now: now).currentStreakDays, 0)
        XCTAssertEqual(report(counters, .week, scope: .group(groupID), now: now).currentStreakDays, 0)
    }

    // MARK: Scope

    func testPodcastScopeCountsOnlyItsFeed() {
        var counters = Counters()
        add(&counters, date(2026, 9, 22), seconds: 600, feed: podcastA)
        add(&counters, date(2026, 9, 22), seconds: 900, feed: podcastB)
        counters.completions = [
            .init(date: date(2026, 9, 22), feedID: podcastA.rawValue, groupID: nil),
            .init(date: date(2026, 9, 22), feedID: podcastB.rawValue, groupID: nil),
            .init(date: date(2026, 8, 1), feedID: podcastB.rawValue, groupID: nil)
        ]
        let now = date(2026, 9, 23)
        let scoped = report(counters, .week, scope: .podcast(podcastB), now: now)
        XCTAssertEqual(scoped.totalSeconds, 900)
        XCTAssertEqual(scoped.episodesCompleted, 1)
        XCTAssertEqual(scoped.episodesPlayed, 2)
        XCTAssertTrue(scoped.podcasts.isEmpty)
        XCTAssertTrue(scoped.groups.isEmpty)

        let all = report(counters, .week, now: now)
        XCTAssertEqual(all.totalSeconds, 1_500)
        XCTAssertEqual(all.episodesCompleted, 2)
        XCTAssertEqual(all.episodesPlayed, 3)
    }

    func testGroupScopeUsesGroupSecondsAndHasNoPodcastOrGroupShares() {
        var counters = Counters()
        add(&counters, date(2026, 9, 22), seconds: 1_200, feed: podcastA, group: groupID)
        add(&counters, date(2026, 9, 22), seconds: 3_000, feed: podcastB)  // not from the group
        counters.sessions = [session(date(2026, 9, 22, hour: 8), seconds: 600, feed: podcastA, group: groupID)]
        let result = report(counters, .week, scope: .group(groupID), now: date(2026, 9, 23))
        XCTAssertEqual(result.totalSeconds, 1_200)
        XCTAssertTrue(result.podcasts.isEmpty)
        XCTAssertTrue(result.groups.isEmpty)
    }

    func testAllScopeSharesAreSortedDropZerosAndBreakTiesById() {
        var counters = Counters()
        add(&counters, date(2026, 9, 22), seconds: 600, feed: FeedID(rawValue: "b"), group: groupID)
        add(&counters, date(2026, 9, 22), seconds: 600, feed: FeedID(rawValue: "a"))
        add(&counters, date(2026, 9, 22), seconds: 1_200, feed: FeedID(rawValue: "c"))
        add(&counters, date(2026, 9, 22), seconds: 0, feed: FeedID(rawValue: "zero"))
        let result = report(counters, .week, now: date(2026, 9, 23))
        XCTAssertEqual(result.podcasts.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(result.podcasts.map(\.fraction), [1, 0.5, 0.5])
        XCTAssertEqual(result.groups.map(\.id), [groupID.uuidString])
        XCTAssertEqual(result.groups.first?.fraction, 1)
    }

    // MARK: Sessions

    func testAverageSessionUsesQualifyingSessionsStartingInThePeriod() {
        var counters = Counters()
        counters.sessions = [
            session(date(2026, 9, 21), seconds: 600),
            session(date(2026, 9, 22), seconds: 1_800),
            session(date(2026, 9, 22, hour: 20), seconds: 59),  // too short
            session(date(2026, 9, 10), seconds: 7_200)  // earlier week
        ]
        let now = date(2026, 9, 23)
        XCTAssertEqual(report(counters, .week, now: now).averageSessionSeconds, 1_200)
        XCTAssertNil(report(counters, .week, now: date(2026, 9, 1)).averageSessionSeconds)
        XCTAssertEqual(report(counters, .allTime, now: now).averageSessionSeconds ?? 0, 3_200, accuracy: 0.001)
    }

    func testMostRecentSessionWording() {
        let now = date(2026, 9, 23)
        func recent(_ start: Date, seconds: Double = 1_680) -> String? {
            var counters = Counters()
            counters.sessions = [session(start, seconds: seconds)]
            return report(counters, .week, now: now).mostRecentSession
        }
        XCTAssertEqual(recent(date(2026, 9, 23, hour: 8)), "Today · 28 min")
        XCTAssertEqual(recent(date(2026, 9, 22, hour: 23), seconds: 720), "Yesterday · 12 min")
        XCTAssertEqual(recent(date(2026, 9, 21), seconds: 2_400), "Monday · 40 min")
        XCTAssertEqual(recent(date(2026, 8, 12), seconds: 2_400), "12 August · 40 min")
        XCTAssertNil(recent(date(2026, 9, 23), seconds: 30))
    }

    func testMostRecentSessionIgnoresTheSelectedPeriodAndOtherScopes() {
        var counters = Counters()
        counters.sessions = [
            session(date(2026, 8, 12), seconds: 2_400, feed: podcastA),
            session(date(2026, 9, 22), seconds: 600, feed: podcastB)
        ]
        let now = date(2026, 9, 23)
        XCTAssertEqual(
            report(counters, .week, scope: .podcast(podcastA), now: now).mostRecentSession, "12 August · 40 min")
        XCTAssertEqual(report(counters, .week, now: now).mostRecentSession, "Yesterday · 10 min")
    }

    // MARK: Formatting

    func testTotalFormatFloorsToWholeMinutes() {
        XCTAssertEqual(StatisticsFormat.total(0), "0 m")
        XCTAssertEqual(StatisticsFormat.total(59), "0 m")
        XCTAssertEqual(StatisticsFormat.total(45 * 60 + 59), "45 m")
        XCTAssertEqual(StatisticsFormat.total(7 * 3_600 + 6 * 60), "7 h 06 m")
        XCTAssertEqual(StatisticsFormat.total(12 * 3_600 + 45 * 60), "12 h 45 m")
    }

    func testSessionStreakAndSpokenFormats() {
        XCTAssertEqual(StatisticsFormat.session(10), "1 min")
        XCTAssertEqual(StatisticsFormat.session(27 * 60), "27 min")
        XCTAssertEqual(StatisticsFormat.session(65 * 60), "1 h 05 min")
        XCTAssertEqual(StatisticsFormat.streak(0), "0 days")
        XCTAssertEqual(StatisticsFormat.streak(1), "1 day")
        XCTAssertEqual(StatisticsFormat.streak(6), "6 days")
        XCTAssertEqual(StatisticsFormat.spokenDuration(2 * 3_600 + 18 * 60), "2 hours, 18 minutes")
        XCTAssertEqual(StatisticsFormat.spokenDuration(60), "1 minute")
    }
}
