import FeedHouseCore
import Foundation

/// The span the statistics screens show: the last 7 days, the last 30 days or the last 12 months, ending today.
/// Earlier spans are reached by paging back (`offset` −1, −2, …), so a new week or month never starts empty.
enum StatisticsPeriod: String, CaseIterable, Identifiable, Hashable, Sendable {
    case week, month, year

    var id: Self { self }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        }
    }

    /// "the previous 7 days", for the comparison line.
    var previousSpan: String {
        switch self {
        case .week: "the previous 7 days"
        case .month: "the previous 30 days"
        case .year: "the previous 12 months"
        }
    }
}

enum StatisticsScope: Hashable, Sendable {
    case all
    case podcast(FeedID)
    case group(UUID)
}

struct StatisticsBar: Equatable, Identifiable, Sendable {
    let id: Int
    let label: String
    let accessibilityLabel: String
    let seconds: TimeInterval
    let isHighlighted: Bool
}

struct StatisticsChart: Equatable, Sendable {
    let title: String
    let bars: [StatisticsBar]
    /// Height of the dashed average line, in the bars' unit (a day, or a month for the year); nil with no listening.
    let averageSeconds: TimeInterval?
    let callout: String?
}

struct StatisticsShare: Equatable, Identifiable, Sendable {
    let id: String
    let seconds: TimeInterval
    let fraction: Double
}

/// Everything the statistics screens show for one span and scope, computed from the counters alone.
struct ListeningStatisticsReport: Equatable, Sendable {
    let period: StatisticsPeriod
    let scope: StatisticsScope
    /// 0 is the span ending today; −1 the one before it.
    let offset: Int
    let hasAnyListening: Bool
    let totalSeconds: TimeInterval
    /// "8–14 Dec", "15 Nov – 14 Dec", "Jan – Dec 2026"; the year is added when it isn't this year.
    let rangeLabel: String
    /// "1 h 19 m a day", "12 h 40 m a month".
    let averageText: String
    /// "18% more than the previous 7 days"; nil when the previous span has no listening.
    let comparison: String?
    /// The comparison's signed percentage, for its arrow.
    let change: Int?
    let canGoBack: Bool
    let canGoForward: Bool
    let episodesCompleted: Int
    let episodesPlayed: Int
    /// The span's longest day: "Sat 12 Dec" and its time.
    let longestDay: String?
    let longestDaySeconds: TimeInterval?
    let currentStreakDays: Int
    let chart: StatisticsChart
    let podcasts: [StatisticsShare]
    let groups: [StatisticsShare]
    let averageSessionSeconds: TimeInterval?
    let mostRecentSession: String?
    /// Everything ever counted in this scope, and the first day of it ("30 August 2025").
    let allTimeSeconds: TimeInterval
    let firstDay: String?

    /// Seconds of listening that make a day count toward the streak and a session count toward its statistics.
    private static let minimumSeconds: TimeInterval = 60

    init(
        counters: ListeningStatistics.Counters,
        period: StatisticsPeriod,
        scope: StatisticsScope,
        offset: Int = 0,
        now: Date,
        calendar: Calendar
    ) {
        self.period = period
        self.scope = scope
        self.offset = min(0, offset)
        let scoped = ScopedCounters(counters: counters, scope: scope)
        let formats = DateFormats(calendar: calendar)
        let today = calendar.startOfDay(for: now)
        let window = Window(period: period, offset: self.offset, today: today, calendar: calendar)
        let previous = Window(period: period, offset: self.offset - 1, today: today, calendar: calendar)
        let days = scoped.days

        // Days of the span, in order, with their seconds.
        let inWindow = days.filter { $0.key >= window.startKey && $0.key < window.endKey }
        let total = inWindow.reduce(0) { $0 + $1.seconds }
        totalSeconds = total
        hasAnyListening = counters.secondsByDay.values.contains { $0.values.contains { $0 > 0 } }

        let bars = Self.bars(window: window, inWindow: inWindow, formats: formats, calendar: calendar)
        let average = bars.isEmpty ? 0 : total / Double(bars.count)
        averageText = "\(StatisticsFormat.total(average)) \(period == .year ? "a month" : "a day")"
        chart = Self.makeChart(
            title: period == .year ? "Monthly listening" : "Daily listening",
            bars: bars, averageSeconds: total > 0 ? average : nil
        )

        rangeLabel = Self.rangeLabel(window: window, today: today, calendar: calendar)

        let previousTotal = days
            .filter { $0.key >= previous.startKey && $0.key < previous.endKey }
            .reduce(0) { $0 + $1.seconds }
        if previousTotal > 0 {
            let percent = Int(((total - previousTotal) / previousTotal * 100).rounded())
            change = percent
            comparison = percent == 0
                ? "Same as \(period.previousSpan)"
                : "\(abs(percent))% \(percent > 0 ? "more" : "less") than \(period.previousSpan)"
        } else {
            change = nil
            comparison = nil
        }

        let firstKey = days.first { $0.seconds > 0 }?.key
        canGoBack = firstKey.map { $0 < window.startKey } ?? false
        canGoForward = self.offset < 0
        allTimeSeconds = days.reduce(0) { $0 + $1.seconds }
        firstDay = firstKey
            .flatMap { ListeningStatistics.date(fromDayKey: $0, calendar: calendar) }
            .map { formats.dayMonthYear.string(from: $0) }

        let longest = inWindow.reduce(nil) { (best: ScopedCounters.Day?, day) in
            guard day.seconds > 0 else { return best }
            guard let best else { return day }
            return day.seconds > best.seconds ? day : best
        }
        longestDaySeconds = longest?.seconds
        longestDay = longest
            .flatMap { ListeningStatistics.date(fromDayKey: $0.key, calendar: calendar) }
            .map { formats.weekdayDayMonth.string(from: $0) }

        let completions = counters.completions.filter { scoped.contains(feedID: $0.feedID, groupID: $0.groupID) }
        episodesPlayed = completions.count
        episodesCompleted = completions.filter { $0.date >= window.start && $0.date < window.end }.count

        currentStreakDays = scope == .all
            ? Self.streak(counters: counters, today: today, calendar: calendar) : 0

        let sessions = counters.sessions.filter {
            $0.seconds >= Self.minimumSeconds && scoped.contains(feedID: $0.feedID, groupID: $0.groupID)
        }
        let inSpan = sessions.filter { $0.start >= window.start && $0.start < window.end }
        averageSessionSeconds = inSpan.isEmpty ? nil : inSpan.reduce(0) { $0 + $1.seconds } / Double(inSpan.count)
        mostRecentSession = sessions.max { $0.start < $1.start }.map {
            Self.recentSessionText($0, today: today, formats: formats, calendar: calendar)
        }

        switch scope {
        case .all:
            let range = window.startKey..<window.endKey
            podcasts = Self.shares(Self.sum(counters.secondsByDay, in: range))
            groups = Self.shares(Self.sum(counters.groupSecondsByDay, in: range))
        case .group, .podcast:
            podcasts = []
            groups = []
        }
    }
}

// MARK: - Computation

private extension ListeningStatisticsReport {
    /// Counters narrowed to one scope.
    struct ScopedCounters {
        struct Day {
            let key: String
            let seconds: TimeInterval
        }

        let counters: ListeningStatistics.Counters
        let scope: StatisticsScope

        /// Every day with a bucket in this scope, oldest first ("yyyy-MM-dd" sorts by date).
        var days: [Day] {
            let source = scope.isGroup ? counters.groupSecondsByDay : counters.secondsByDay
            return source.keys.sorted().map { Day(key: $0, seconds: seconds(on: $0)) }
        }

        func seconds(on key: String) -> TimeInterval {
            switch scope {
            case .all: counters.secondsByDay[key]?.values.reduce(0, +) ?? 0
            case .podcast(let feed): counters.secondsByDay[key]?[feed.rawValue] ?? 0
            case .group(let group): counters.groupSecondsByDay[key]?[group.uuidString] ?? 0
            }
        }

        func contains(feedID: String, groupID: String?) -> Bool {
            switch scope {
            case .all: true
            case .podcast(let feed): feedID == feed.rawValue
            case .group(let group): groupID == group.uuidString
            }
        }
    }

    /// The span's bounds and the start of each bar: days, or months for the year.
    struct Window {
        let period: StatisticsPeriod
        let start: Date
        /// Exclusive.
        let end: Date
        let barStarts: [Date]
        let startKey: String
        let endKey: String

        init(period: StatisticsPeriod, offset: Int, today: Date, calendar: Calendar) {
            self.period = period
            switch period {
            case .week, .month:
                let length = period == .week ? 7 : 30
                let lastDay = calendar.date(byAdding: .day, value: offset * length, to: today) ?? today
                let first = calendar.date(byAdding: .day, value: 1 - length, to: lastDay) ?? lastDay
                start = first
                end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
                barStarts = (0..<length).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
            case .year:
                let thisMonth = calendar.dateInterval(of: .month, for: today)?.start ?? today
                let lastMonth = calendar.date(byAdding: .month, value: offset * 12, to: thisMonth) ?? thisMonth
                let first = calendar.date(byAdding: .month, value: -11, to: lastMonth) ?? lastMonth
                start = first
                end = calendar.date(byAdding: .month, value: 1, to: lastMonth) ?? lastMonth
                barStarts = (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: first) }
            }
            startKey = ListeningStatistics.dayKey(start, calendar: calendar)
            endKey = ListeningStatistics.dayKey(end, calendar: calendar)
        }

        /// The last day the span covers.
        func lastDay(calendar: Calendar) -> Date {
            calendar.date(byAdding: .day, value: -1, to: end) ?? end
        }
    }

    /// Formatters built once per report, all bound to the calendar's locale and time zone.
    struct DateFormats {
        let weekdayDayMonth: DateFormatter
        let longWeekdayDayMonth: DateFormatter
        let weekday: DateFormatter
        let dayMonth: DateFormatter
        let dayMonthYear: DateFormatter
        let monthYear: DateFormatter
        let shortMonthYear: DateFormatter

        init(calendar: Calendar) {
            func make(_ template: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.calendar = calendar
                formatter.locale = calendar.locale ?? .autoupdatingCurrent
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter
            }
            weekdayDayMonth = make("EEEdMMM")
            longWeekdayDayMonth = make("EEEEdMMMM")
            weekday = make("EEEE")
            dayMonth = make("dMMMM")
            dayMonthYear = make("dMMMMyyyy")
            monthYear = make("MMMMyyyy")
            shortMonthYear = make("MMMyyyy")
        }
    }

    static func bars(
        window: Window, inWindow: [ScopedCounters.Day], formats: DateFormats, calendar: Calendar
    ) -> [(label: String, spoken: String, callout: String, seconds: TimeInterval)] {
        let byKey = Dictionary(inWindow.map { ($0.key, $0.seconds) }, uniquingKeysWith: +)
        let count = window.barStarts.count
        switch window.period {
        case .week:
            let symbols = calendar.shortWeekdaySymbols
            return window.barStarts.map { date in
                let key = ListeningStatistics.dayKey(date, calendar: calendar)
                let weekday = symbols[(calendar.component(.weekday, from: date) - 1) % symbols.count]
                return (weekday, formats.longWeekdayDayMonth.string(from: date),
                        formats.weekdayDayMonth.string(from: date), byKey[key] ?? 0)
            }
        case .month:
            // Every seventh day is labelled, counting back from today's bar.
            return window.barStarts.enumerated().map { index, date in
                let key = ListeningStatistics.dayKey(date, calendar: calendar)
                let label = (count - 1 - index) % 7 == 0 ? String(calendar.component(.day, from: date)) : ""
                return (label, formats.dayMonth.string(from: date), formats.weekdayDayMonth.string(from: date),
                        byKey[key] ?? 0)
            }
        case .year:
            let symbols = calendar.veryShortMonthSymbols
            var monthly = [TimeInterval](repeating: 0, count: count)
            let monthKeys = window.barStarts.map { String(ListeningStatistics.dayKey($0, calendar: calendar).prefix(7)) }
            let indexByMonth = Dictionary(monthKeys.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            for day in inWindow {
                if let index = indexByMonth[String(day.key.prefix(7))] { monthly[index] += day.seconds }
            }
            return window.barStarts.enumerated().map { index, date in
                let label = symbols.isEmpty ? "" : symbols[(calendar.component(.month, from: date) - 1) % symbols.count]
                return (label, formats.monthYear.string(from: date), formats.shortMonthYear.string(from: date),
                        monthly[index])
            }
        }
    }

    static func makeChart(
        title: String,
        bars: [(label: String, spoken: String, callout: String, seconds: TimeInterval)],
        averageSeconds: TimeInterval?
    ) -> StatisticsChart {
        let seconds = bars.map(\.seconds)
        let highlighted = highlightedIndex(seconds)
        return StatisticsChart(
            title: title,
            bars: bars.indices.map { index in
                StatisticsBar(
                    id: index,
                    label: bars[index].label,
                    accessibilityLabel: "\(bars[index].spoken), \(StatisticsFormat.spokenDuration(seconds[index]))",
                    seconds: seconds[index],
                    isHighlighted: index == highlighted)
            },
            averageSeconds: averageSeconds,
            callout: highlighted.map { "\(bars[$0].callout) · \(StatisticsFormat.total(seconds[$0]))" })
    }

    /// The largest value's index, first on ties; nil when nothing is above zero.
    static func highlightedIndex(_ values: [TimeInterval]) -> Int? {
        var best: Int?
        for index in values.indices where values[index] > 0 && values[index] > (best.map { values[$0] } ?? 0) {
            best = index
        }
        return best
    }

    /// "8–14 Dec", "28 Nov – 4 Dec", "Jan – Dec 2026"; days get the year only when the span isn't in this year.
    static func rangeLabel(window: Window, today: Date, calendar: Calendar) -> String {
        let formatter = DateIntervalFormatter()
        formatter.calendar = calendar
        formatter.locale = calendar.locale ?? .autoupdatingCurrent
        formatter.timeZone = calendar.timeZone
        let lastDay = window.lastDay(calendar: calendar)
        switch window.period {
        case .week, .month:
            let thisYear = calendar.component(.year, from: today)
            let sameYear = calendar.component(.year, from: window.start) == thisYear
                && calendar.component(.year, from: lastDay) == thisYear
            formatter.dateTemplate = sameYear ? "dMMM" : "dMMMy"
        case .year:
            formatter.dateTemplate = "MMMy"
        }
        return formatter.string(from: window.start, to: lastDay)
    }

    /// Days in a row with at least a minute of listening, ending today or, when today has none, yesterday.
    static func streak(counters: ListeningStatistics.Counters, today: Date, calendar: Calendar) -> Int {
        func qualifies(_ date: Date) -> Bool {
            let key = ListeningStatistics.dayKey(date, calendar: calendar)
            return (counters.secondsByDay[key]?.values.reduce(0, +) ?? 0) >= minimumSeconds
        }
        var day = today
        if !qualifies(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return 0 }
            day = yesterday
        }
        var count = 0
        while count <= counters.secondsByDay.count, qualifies(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    static func recentSessionText(
        _ session: ListeningStatistics.Session, today: Date, formats: DateFormats, calendar: Calendar
    ) -> String {
        let sessionDay = calendar.startOfDay(for: session.start)
        let age = calendar.dateComponents([.day], from: sessionDay, to: today).day ?? 0
        let when: String
        switch age {
        case ...0: when = "Today"
        case 1: when = "Yesterday"
        case 2...6: when = formats.weekday.string(from: session.start)
        default: when = formats.dayMonth.string(from: session.start)
        }
        return "\(when) · \(StatisticsFormat.session(session.seconds))"
    }

    /// Sums per-day, per-id seconds over the days whose keys fall in `range`.
    static func sum(_ source: [String: [String: Double]], in range: Range<String>) -> [String: Double] {
        var result: [String: Double] = [:]
        for (key, entries) in source where range.contains(key) {
            for (id, seconds) in entries { result[id, default: 0] += seconds }
        }
        return result
    }

    /// Largest first, id as the tie-break; zero entries dropped; fractions are relative to the largest.
    static func shares(_ seconds: [String: Double]) -> [StatisticsShare] {
        let entries = seconds.filter { $0.value > 0 }.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }
        guard let largest = entries.first?.value else { return [] }
        return entries.map { StatisticsShare(id: $0.key, seconds: $0.value, fraction: $0.value / largest) }
    }
}

private extension StatisticsScope {
    var isGroup: Bool {
        if case .group = self { return true }
        return false
    }
}

// MARK: - Formatting

enum StatisticsFormat {
    /// Whole minutes, rounded down: "12 h 45 m", "7 h 06 m", "45 m", "0 m".
    static func total(_ seconds: TimeInterval) -> String {
        let minutes = wholeMinutes(seconds)
        guard minutes >= 60 else { return "\(minutes) m" }
        let remainder = minutes % 60
        return "\(minutes / 60) h \(remainder < 10 ? "0" : "")\(remainder) m"
    }

    /// "27 min", "1 h 05 min"; anything under a minute reads "1 min".
    static func session(_ seconds: TimeInterval) -> String {
        let minutes = max(1, wholeMinutes(seconds))
        guard minutes >= 60 else { return "\(minutes) min" }
        let remainder = minutes % 60
        return "\(minutes / 60) h \(remainder < 10 ? "0" : "")\(remainder) min"
    }

    static func streak(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    /// "312 h 05 m in total since 30 August 2025." and, on the overview, where it's counted.
    static func footer(_ report: ListeningStatisticsReport, includesPrivacy: Bool = true) -> String {
        var parts: [String] = []
        if let first = report.firstDay, report.allTimeSeconds > 0 {
            parts.append("\(total(report.allTimeSeconds)) in total since \(first).")
        }
        if includesPrivacy {
            parts.append("Calculated on this iPhone. Listening history is never included in usage analytics.")
        }
        return parts.joined(separator: " ")
    }

    /// "2 hours, 18 minutes" for VoiceOver.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let minutes = wholeMinutes(seconds)
        let hours = minutes / 60
        let remainder = minutes % 60
        func unit(_ value: Int, _ name: String) -> String { "\(value) \(name)\(value == 1 ? "" : "s")" }
        if hours == 0 { return unit(remainder, "minute") }
        if remainder == 0 { return unit(hours, "hour") }
        return "\(unit(hours, "hour")), \(unit(remainder, "minute"))"
    }

    private static func wholeMinutes(_ seconds: TimeInterval) -> Int {
        Int(max(0, seconds) / 60)
    }
}
