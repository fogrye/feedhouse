import FeedHouseCore
import Foundation

enum StatisticsPeriod: String, CaseIterable, Identifiable, Hashable, Sendable {
    case week, month, allTime

    var id: Self { self }

    var title: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .allTime: "All Time"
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
    let callout: String?
}

struct StatisticsShare: Equatable, Identifiable, Sendable {
    let id: String
    let seconds: TimeInterval
    let fraction: Double
}

/// Everything the statistics screens show for one period and scope, computed from the counters alone.
struct ListeningStatisticsReport: Equatable, Sendable {
    let period: StatisticsPeriod
    let scope: StatisticsScope
    let hasAnyListening: Bool
    let totalSeconds: TimeInterval
    let periodLabel: String
    let comparison: String?
    let episodesCompleted: Int
    let episodesPlayed: Int
    let longestDay: String?
    let currentStreakDays: Int
    let chart: StatisticsChart
    let podcasts: [StatisticsShare]
    let groups: [StatisticsShare]
    let averageSessionSeconds: TimeInterval?
    let mostRecentSession: String?

    /// Seconds of listening that make a day count toward the streak and a session count toward its statistics.
    private static let minimumSeconds: TimeInterval = 60

    init(
        counters: ListeningStatistics.Counters,
        period: StatisticsPeriod,
        scope: StatisticsScope,
        now: Date,
        calendar: Calendar
    ) {
        self.period = period
        self.scope = scope
        let scoped = ScopedCounters(counters: counters, scope: scope)
        let formats = DateFormats(calendar: calendar)
        let today = calendar.startOfDay(for: now)

        let computed: Computed
        switch period {
        case .week, .month:
            computed = Self.dayPeriod(
                period, scoped: scoped, formats: formats, now: now, today: today, calendar: calendar)
        case .allTime:
            computed = Self.allTime(scoped: scoped, formats: formats, now: now, calendar: calendar)
        }

        hasAnyListening = counters.secondsByDay.values.contains { $0.values.contains { $0 > 0 } }
        totalSeconds = computed.total
        periodLabel = computed.periodLabel
        comparison = computed.comparison
        longestDay = computed.longestDay
        chart = computed.chart

        let interval = computed.interval
        let inPeriod: (Date) -> Bool = { date in interval.map { $0.start <= date && date < $0.end } ?? true }

        let completions = counters.completions.filter { scoped.contains(feedID: $0.feedID, groupID: $0.groupID) }
        episodesPlayed = completions.count
        episodesCompleted = completions.filter { inPeriod($0.date) }.count

        currentStreakDays = scope == .all
            ? Self.streak(counters: counters, today: today, calendar: calendar) : 0

        let sessions = counters.sessions.filter {
            $0.seconds >= Self.minimumSeconds && scoped.contains(feedID: $0.feedID, groupID: $0.groupID)
        }
        let inPeriodSessions = sessions.filter { inPeriod($0.start) }
        averageSessionSeconds = inPeriodSessions.isEmpty
            ? nil : inPeriodSessions.reduce(0) { $0 + $1.seconds } / Double(inPeriodSessions.count)
        mostRecentSession = sessions.max { $0.start < $1.start }.map {
            Self.recentSessionText($0, today: today, formats: formats, calendar: calendar)
        }

        switch scope {
        case .all:
            podcasts = Self.shares(Self.sum(counters.secondsByDay, keys: computed.dayKeys))
            groups = Self.shares(Self.sum(counters.groupSecondsByDay, keys: computed.dayKeys))
        case .group, .podcast:
            podcasts = []
            groups = []
        }
    }
}

// MARK: - Computation

private extension ListeningStatisticsReport {
    /// What the period-specific branch contributes before the shared sections are derived.
    struct Computed {
        var total: TimeInterval
        var periodLabel: String
        var comparison: String?
        var longestDay: String?
        var chart: StatisticsChart
        /// The period's span for filtering completions and sessions; nil covers all time.
        var interval: DateInterval?
        /// The period's day keys; nil covers every day.
        var dayKeys: [String]?
    }

    /// Counters narrowed to one scope.
    struct ScopedCounters {
        let counters: ListeningStatistics.Counters
        let scope: StatisticsScope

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

    /// Formatters built once per report, all bound to the calendar's locale and time zone.
    struct DateFormats {
        let weekday: DateFormatter
        let shortWeekday: DateFormatter
        let dayMonth: DateFormatter
        let dayMonthYear: DateFormatter
        let monthYear: DateFormatter
        let shortMonth: DateFormatter

        init(calendar: Calendar) {
            func make(_ template: String) -> DateFormatter {
                let formatter = DateFormatter()
                formatter.calendar = calendar
                formatter.locale = calendar.locale ?? .autoupdatingCurrent
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter
            }
            weekday = make("EEEE")
            shortWeekday = make("EEE")
            dayMonth = make("dMMMM")
            dayMonthYear = make("dMMMMyyyy")
            monthYear = make("MMMMyyyy")
            shortMonth = make("MMM")
        }
    }

    static func dayPeriod(
        _ period: StatisticsPeriod,
        scoped: ScopedCounters,
        formats: DateFormats,
        now: Date,
        today: Date,
        calendar: Calendar
    ) -> Computed {
        let isWeek = period == .week
        let component: Calendar.Component = isWeek ? .weekOfYear : .month
        let interval = calendar.dateInterval(of: component, for: now) ?? DateInterval(start: today, duration: 86_400)
        let start = interval.start
        let dayCount = isWeek ? 7 : (calendar.range(of: .day, in: .month, for: now)?.count ?? 30)
        let dates = (0..<dayCount).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let keys = dates.map { ListeningStatistics.dayKey($0, calendar: calendar) }
        let seconds = keys.map { scoped.seconds(on: $0) }

        let bars = zip(dates, seconds).map { date, value -> (String, String, String) in
            let dayNumber = calendar.component(.day, from: date)
            if isWeek {
                let symbols = calendar.shortWeekdaySymbols
                let label = symbols[(calendar.component(.weekday, from: date) - 1) % symbols.count]
                return (label, formats.weekday.string(from: date), formats.shortWeekday.string(from: date))
            }
            return ((dayNumber - 1) % 7 == 0 ? String(dayNumber) : "", formats.dayMonth.string(from: date),
                    formats.dayMonth.string(from: date))
        }
        let chart = makeChart(
            title: "Daily listening", seconds: seconds,
            texts: bars.map { (label: $0.0, spoken: $0.1, callout: $0.2) })

        let longestIndex = highlightedIndex(seconds)
        let longestDay = longestIndex.map { index in
            (isWeek ? formats.weekday : formats.dayMonth).string(from: dates[index])
        }

        let elapsed = max(1, (calendar.dateComponents([.day], from: start, to: today).day ?? 0) + 1)
        let previousStart = calendar.date(byAdding: component, value: -1, to: start) ?? start
        let previousEnd = calendar.dateInterval(of: component, for: previousStart)?.end ?? start
        let comparison = comparisonText(
            scoped: scoped, calendar: calendar, start: start, previousStart: previousStart, previousEnd: previousEnd,
            days: elapsed, unit: isWeek ? "week" : "month")

        return Computed(
            total: seconds.reduce(0, +),
            periodLabel: isWeek
                ? "Week of \(formats.dayMonth.string(from: start))" : formats.monthYear.string(from: start),
            comparison: comparison, longestDay: longestDay, chart: chart, interval: interval, dayKeys: keys)
    }

    static func allTime(
        scoped: ScopedCounters, formats: DateFormats, now: Date, calendar: Calendar
    ) -> Computed {
        let current = calendar.dateComponents([.year, .month], from: now)
        let firstBucket = (current.year ?? 0) * 12 + (current.month ?? 1) - 1 - 11
        var buckets = [TimeInterval](repeating: 0, count: 12)
        var total: TimeInterval = 0
        var firstKey: String?
        var longest: (key: String, seconds: TimeInterval)?
        for key in scoped.counters.secondsByDay.keys {
            let seconds = scoped.seconds(on: key)
            guard seconds > 0 else { continue }
            total += seconds
            if firstKey.map({ key < $0 }) ?? true { firstKey = key }
            if let best = longest {
                if seconds > best.seconds || (seconds == best.seconds && key < best.key) { longest = (key, seconds) }
            } else {
                longest = (key, seconds)
            }
            if let year = Int(key.prefix(4)), let month = Int(key.dropFirst(5).prefix(2)) {
                let index = year * 12 + month - 1 - firstBucket
                if buckets.indices.contains(index) { buckets[index] += seconds }
            }
        }

        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        let months = (0..<12).map { calendar.date(byAdding: .month, value: $0 - 11, to: monthStart) ?? monthStart }
        let symbols = calendar.veryShortMonthSymbols
        let texts = months.map { date in
            (
                label: symbols.isEmpty ? "" : symbols[(calendar.component(.month, from: date) - 1) % symbols.count],
                spoken: formats.monthYear.string(from: date),
                callout: formats.shortMonth.string(from: date)
            )
        }
        let chart = makeChart(title: "Monthly listening", seconds: buckets, texts: texts)

        let firstDate = firstKey.flatMap { ListeningStatistics.date(fromDayKey: $0, calendar: calendar) }
        let longestDate = longest.flatMap { ListeningStatistics.date(fromDayKey: $0.key, calendar: calendar) }
        return Computed(
            total: total,
            periodLabel: firstDate.map { "Since \(formats.dayMonthYear.string(from: $0))" } ?? "",
            comparison: nil,
            longestDay: longestDate.map { formats.dayMonthYear.string(from: $0) },
            chart: chart, interval: nil, dayKeys: nil)
    }

    static func makeChart(
        title: String, seconds: [TimeInterval], texts: [(label: String, spoken: String, callout: String)]
    ) -> StatisticsChart {
        let highlighted = highlightedIndex(seconds)
        let bars = seconds.indices.map { index in
            StatisticsBar(
                id: index,
                label: texts[index].label,
                accessibilityLabel: "\(texts[index].spoken), \(StatisticsFormat.spokenDuration(seconds[index]))",
                seconds: seconds[index],
                isHighlighted: index == highlighted)
        }
        let callout = highlighted.map {
            "\(texts[$0].callout) · \(StatisticsFormat.total(seconds[$0]))"
        }
        return StatisticsChart(title: title, bars: bars, callout: callout)
    }

    /// The largest value's index, first on ties; nil when nothing is above zero.
    static func highlightedIndex(_ values: [TimeInterval]) -> Int? {
        var best: Int?
        for index in values.indices where values[index] > 0 && values[index] > (best.map { values[$0] } ?? 0) {
            best = index
        }
        return best
    }

    static func comparisonText(
        scoped: ScopedCounters, calendar: Calendar, start: Date, previousStart: Date, previousEnd: Date,
        days: Int, unit: String
    ) -> String? {
        func span(from first: Date, days: Int) -> TimeInterval {
            (0..<days).reduce(0) { sum, offset in
                guard let date = calendar.date(byAdding: .day, value: offset, to: first) else { return sum }
                return sum + scoped.seconds(on: ListeningStatistics.dayKey(date, calendar: calendar))
            }
        }
        // The previous span never runs past the previous period's own length.
        let previousLength = calendar.dateComponents([.day], from: previousStart, to: previousEnd).day ?? days
        let previous = span(from: previousStart, days: min(days, previousLength))
        guard previous > 0 else { return nil }
        let percent = Int(((span(from: start, days: days) - previous) / previous * 100).rounded())
        if percent == 0 { return "Same as the \(unit) before" }
        return "\(abs(percent))% \(percent > 0 ? "more" : "less") than the \(unit) before"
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

    /// Sums per-day, per-id seconds over `keys`, or over every day when `keys` is nil.
    static func sum(_ source: [String: [String: Double]], keys: [String]?) -> [String: Double] {
        var result: [String: Double] = [:]
        func add(_ entries: [String: Double]) {
            for (id, seconds) in entries { result[id, default: 0] += seconds }
        }
        if let keys {
            for key in keys { if let entries = source[key] { add(entries) } }
        } else {
            for entries in source.values { add(entries) }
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
