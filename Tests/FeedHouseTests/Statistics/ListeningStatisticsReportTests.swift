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
        offset: Int = 0, calendar: Calendar? = nil
    ) -> ListeningStatisticsReport {
        ListeningStatisticsReport(
            counters: counters, period: period, scope: scope, offset: offset, now: now,
            calendar: calendar ?? self.calendar)
    }

    private func session(
        _ start: Date, seconds: Double, feed: FeedID? = nil, group: UUID? = nil
    ) -> ListeningStatistics.Session {
        ListeningStatistics.Session(
            start: start, end: start.addingTimeInterval(seconds), feedID: (feed ?? podcastA).rawValue,
            groupID: group?.uuidString, seconds: seconds)
    }

    private func text(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    private func interval(_ from: Date, _ to: Date, _ template: String) -> String {
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale
        formatter.timeZone = calendar.timeZone
        formatter.dateTemplate = template
        return formatter.string(from: from, to: to)
    }

    // MARK: Week

    func testWeekIsTheLastSevenDaysEndingToday() {
        var counters = Counters()
        add(&counters, date(2026, 9, 16), seconds: 1_000)  // before the span
        add(&counters, date(2026, 9, 17), seconds: 100)
        add(&counters, date(2026, 9, 23), seconds: 300)
        add(&counters, date(2026, 9, 24), seconds: 5_000)  // after today
        let result = report(counters, .week, now: date(2026, 9, 23))
        XCTAssertEqual(result.chart.bars.map(\.label), ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"])
        XCTAssertEqual(result.chart.bars.map(\.seconds), [100, 0, 0, 0, 0, 0, 300])
        XCTAssertEqual(result.totalSeconds, 400)
        XCTAssertEqual(result.chart.title, "Daily listening")
    }

    func testWeekOnAMondayStillShowsThePreviousSixDays() {
        var counters = Counters()
        for day in 15...20 { add(&counters, date(2026, 9, day), seconds: 600) }
        let result = report(counters, .week, now: date(2026, 9, 21))
        XCTAssertEqual(result.totalSeconds, 3_600)
        XCTAssertEqual(result.chart.bars.map(\.seconds), [600, 600, 600, 600, 600, 600, 0])
        XCTAssertEqual(result.chart.bars.last?.label, "Mon")
    }

    func testWeekAcrossDaylightSavingChangeStillHasSevenBarsWithTheRightKeys() {
        // Clocks go back on Sunday 25 October 2026 in Europe/London; that day has 25 hours.
        var counters = Counters()
        for day in 18...25 { add(&counters, date(2026, 10, day), seconds: Double(day) * 60) }
        add(&counters, date(2026, 10, 26), seconds: 9_999)
        let result = report(counters, .week, now: date(2026, 10, 25))
        XCTAssertEqual(result.chart.bars.count, 7)
        XCTAssertEqual(result.chart.bars.map(\.seconds), (19...25).map { Double($0) * 60 })
    }

    // MARK: Paging

    func testPagingBackShowsTheSevenDaysBefore() {
        var counters = Counters()
        add(&counters, date(2026, 9, 9), seconds: 7_000)
        add(&counters, date(2026, 9, 10), seconds: 100)
        add(&counters, date(2026, 9, 16), seconds: 200)
        add(&counters, date(2026, 9, 17), seconds: 9_000)
        let now = date(2026, 9, 23)
        let current = report(counters, .week, now: now)
        let previous = report(counters, .week, now: now, offset: -1)
        XCTAssertEqual(previous.offset, -1)
        XCTAssertEqual(previous.chart.bars.map(\.seconds), [100, 0, 0, 0, 0, 0, 200])
        XCTAssertEqual(previous.chart.bars.first?.label, "Thu")
        XCTAssertEqual(previous.totalSeconds, 300)
        XCTAssertEqual(previous.rangeLabel, interval(date(2026, 9, 10), date(2026, 9, 16), "dMMM"))
        XCTAssertFalse(current.canGoForward)
        XCTAssertTrue(previous.canGoForward)
        XCTAssertTrue(current.canGoBack)
        XCTAssertTrue(previous.canGoBack)  // 9 Sep is before 10 Sep
        XCTAssertFalse(report(counters, .week, now: now, offset: -2).canGoBack)
    }

    func testCanGoBackOnlyWhileDataExistsBeforeTheSpan() {
        var counters = Counters()
        add(&counters, date(2026, 9, 17), seconds: 60)
        XCTAssertFalse(report(counters, .week, now: date(2026, 9, 23)).canGoBack)
        add(&counters, date(2026, 9, 16), seconds: 60)
        XCTAssertTrue(report(counters, .week, now: date(2026, 9, 23)).canGoBack)
    }

    // MARK: Month

    func testMonthIsThirtyBarsWithEverySeventhDayLabelledFromToday() {
        let result = report(Counters(), .month, now: date(2026, 10, 14))
        XCTAssertEqual(result.chart.bars.count, 30)
        let labels = result.chart.bars.map(\.label)
        XCTAssertEqual(labels.indices.filter { !labels[$0].isEmpty }, [1, 8, 15, 22, 29])
        XCTAssertEqual(labels.last, "14")
        XCTAssertEqual(labels[22], "7")
        XCTAssertEqual(result.rangeLabel, interval(date(2026, 9, 15), date(2026, 10, 14), "dMMM"))
    }

    func testMonthCalloutAndLongestDayUseWeekdayDayAndMonth() {
        var counters = Counters()
        add(&counters, date(2026, 10, 12), seconds: 3_840)
        add(&counters, date(2026, 10, 3), seconds: 600)
        add(&counters, date(2026, 9, 14), seconds: 9_000)  // just outside the 30 days
        let result = report(counters, .month, now: date(2026, 10, 14))
        let expected = text(date(2026, 10, 12), "EEEdMMM")
        XCTAssertEqual(result.longestDay, expected)
        XCTAssertEqual(result.longestDaySeconds, 3_840)
        XCTAssertEqual(result.chart.callout, "\(expected) · 1 h 04 m")
        XCTAssertEqual(result.chart.bars.filter(\.isHighlighted).map(\.id), [27])
    }

    // MARK: Year

    func testYearIsTwelveMonthlyBarsEndingWithTheCurrentMonth() {
        var counters = Counters()
        add(&counters, date(2026, 3, 3), seconds: 40_000)
        add(&counters, date(2026, 3, 20), seconds: 10_700)  // March = 14 h 05 m
        add(&counters, date(2026, 9, 2), seconds: 60)
        add(&counters, date(2025, 8, 30), seconds: 7_200)  // older than twelve months
        let result = report(counters, .year, now: date(2026, 9, 23))
        XCTAssertEqual(result.chart.title, "Monthly listening")
        XCTAssertEqual(result.chart.bars.count, 12)
        XCTAssertEqual(result.chart.bars.first?.label, "O")
        XCTAssertEqual(result.chart.bars.last?.label, "S")
        XCTAssertEqual(result.chart.bars[5].seconds, 50_700)
        XCTAssertEqual(result.chart.bars.last?.seconds, 60)
        XCTAssertEqual(result.chart.callout, "\(text(date(2026, 3, 1), "MMMyyyy")) · 14 h 05 m")
        XCTAssertEqual(result.totalSeconds, 50_760)
        XCTAssertEqual(result.allTimeSeconds, 57_960)
        XCTAssertEqual(result.firstDay, "30 August 2025")
        XCTAssertEqual(result.longestDay, text(date(2026, 3, 3), "EEEdMMM"))
        // August 2025 falls in the previous 12 months.
        XCTAssertEqual(result.comparison, "605% more than the previous 12 months")
        XCTAssertEqual(result.rangeLabel, interval(date(2025, 10, 1), date(2026, 9, 30), "MMMy"))
    }

    func testYearWithoutListeningHasNoFirstDayOrLongestDay() {
        let result = report(Counters(), .year, now: date(2026, 9, 23))
        XCTAssertNil(result.firstDay)
        XCTAssertNil(result.longestDay)
        XCTAssertFalse(result.hasAnyListening)
        XCTAssertNil(result.chart.averageSeconds)
    }

    // MARK: Range label

    func testRangeLabelAddsTheYearOnlyWhenTheSpanIsNotInThisYear() {
        let now = date(2026, 9, 23)
        XCTAssertEqual(
            report(Counters(), .week, now: now).rangeLabel, interval(date(2026, 9, 17), date(2026, 9, 23), "dMMM"))
        let crossing = report(Counters(), .week, now: date(2027, 1, 3))
        XCTAssertEqual(crossing.rangeLabel, interval(date(2026, 12, 28), date(2027, 1, 3), "dMMMy"))
        let lastYear = report(Counters(), .week, now: now, offset: -52)
        XCTAssertTrue(lastYear.rangeLabel.contains("2025"))
        XCTAssertFalse(report(Counters(), .week, now: now).rangeLabel.contains("2026"))
    }

    // MARK: Average

    func testAverageTextDividesTheTotalByTheBars() {
        var week = Counters()
        add(&week, date(2026, 9, 20), seconds: 7 * 3_600)
        let weekly = report(week, .week, now: date(2026, 9, 23))
        XCTAssertEqual(weekly.averageText, "1 h 00 m a day")
        XCTAssertEqual(weekly.chart.averageSeconds, 3_600)

        var year = Counters()
        add(&year, date(2026, 5, 1), seconds: 12 * 3_600)
        let yearly = report(year, .year, now: date(2026, 9, 23))
        XCTAssertEqual(yearly.averageText, "1 h 00 m a month")
        XCTAssertEqual(yearly.chart.averageSeconds, 3_600)
    }

    func testAverageLineIsMissingWhenTheSpanHasNoListening() {
        var counters = Counters()
        add(&counters, date(2026, 8, 1), seconds: 100)
        XCTAssertNil(report(counters, .week, now: date(2026, 9, 23)).chart.averageSeconds)
    }

    // MARK: Comparison

    func testComparisonAgainstThePreviousSevenDays() {
        func comparison(current: Double, previous: Double?) -> (String?, Int?) {
            var counters = Counters()
            add(&counters, date(2026, 9, 21), seconds: current)
            if let previous { add(&counters, date(2026, 9, 14), seconds: previous) }
            add(&counters, date(2026, 9, 9), seconds: 50_000)  // two spans back, not compared
            let result = report(counters, .week, now: date(2026, 9, 23))
            return (result.comparison, result.change)
        }
        XCTAssertTrue(comparison(current: 1_180, previous: 1_000) == ("18% more than the previous 7 days", 18))
        XCTAssertTrue(comparison(current: 820, previous: 1_000) == ("18% less than the previous 7 days", -18))
        XCTAssertTrue(comparison(current: 1_000, previous: 1_000) == ("Same as the previous 7 days", 0))
        XCTAssertTrue(comparison(current: 1_002, previous: 1_000) == ("Same as the previous 7 days", 0))
        XCTAssertTrue(comparison(current: 1_000, previous: nil) == (nil, nil))
    }

    func testMonthComparisonSaysThePrevious30Days() {
        var counters = Counters()
        add(&counters, date(2026, 10, 2), seconds: 600)
        add(&counters, date(2026, 8, 20), seconds: 1_000)
        let result = report(counters, .month, now: date(2026, 10, 5))
        XCTAssertEqual(result.comparison, "40% less than the previous 30 days")
        XCTAssertEqual(result.change, -40)
    }

    func testYearComparisonSaysThePrevious12Months() {
        var counters = Counters()
        add(&counters, date(2026, 5, 2), seconds: 1_500)
        add(&counters, date(2025, 5, 2), seconds: 1_000)
        XCTAssertEqual(
            report(counters, .year, now: date(2026, 9, 23)).comparison, "50% more than the previous 12 months")
    }

    // MARK: Highlight

    func testHighlightIsTheLargestBarAndTheFirstOnTies() {
        var counters = Counters()
        add(&counters, date(2026, 9, 22), seconds: 500)
        add(&counters, date(2026, 9, 24), seconds: 500)
        add(&counters, date(2026, 9, 26), seconds: 300)
        let result = report(counters, .week, now: date(2026, 9, 27))
        XCTAssertEqual(result.chart.bars.filter(\.isHighlighted).map(\.id), [1])
        XCTAssertEqual(result.chart.callout, "\(text(date(2026, 9, 22), "EEEdMMM")) · 8 m")
    }

    func testWeekCalloutAndLongestDayUseTheWeekday() {
        var counters = Counters()
        add(&counters, date(2026, 9, 26), seconds: 8_280)
        add(&counters, date(2026, 9, 25), seconds: 3_000)
        let result = report(counters, .week, now: date(2026, 9, 27))
        let day = text(date(2026, 9, 26), "EEEdMMM")
        XCTAssertEqual(result.chart.callout, "\(day) · 2 h 18 m")
        XCTAssertEqual(result.longestDay, day)
        XCTAssertEqual(result.longestDaySeconds, 8_280)
        XCTAssertEqual(
            result.chart.bars[5].accessibilityLabel,
            "\(text(date(2026, 9, 26), "EEEEdMMMM")), 2 hours, 18 minutes")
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
        XCTAssertNil(result.longestDaySeconds)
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
        XCTAssertEqual(report(counters, .year, now: now).averageSessionSeconds ?? 0, 3_200, accuracy: 0.001)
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
