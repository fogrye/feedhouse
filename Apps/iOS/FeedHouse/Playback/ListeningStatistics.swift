import Foundation
import FeedHouseCore

/// Actual listening time, kept on this device (and inside its iCloud backup, when enabled).
/// Seconds are bucketed by local calendar day and feed (and plan group) so views can slice by period.
@MainActor @Observable
final class ListeningStatistics {
    struct Session: Codable, Equatable, Sendable {
        var start: Date
        var end: Date
        var feedID: String
        var groupID: String?
        var seconds: Double
    }

    struct Completion: Codable, Equatable, Sendable {
        var date: Date
        var feedID: String
        var groupID: String?
    }

    struct Counters: Codable, Equatable, Sendable {
        /// "yyyy-MM-dd" → feed ID → seconds.
        var secondsByDay: [String: [String: Double]] = [:]
        /// "yyyy-MM-dd" → group UUID string → seconds heard while playing from that plan group.
        var groupSecondsByDay: [String: [String: Double]] = [:]
        /// Episodes finished by playback on this iPhone, oldest first.
        var completions: [Completion] = []
        /// Listening sessions, oldest first.
        var sessions: [Session] = []

        init(
            secondsByDay: [String: [String: Double]] = [:],
            groupSecondsByDay: [String: [String: Double]] = [:],
            completions: [Completion] = [],
            sessions: [Session] = []
        ) {
            self.secondsByDay = secondsByDay
            self.groupSecondsByDay = groupSecondsByDay
            self.completions = completions
            self.sessions = sessions
        }

        private enum CodingKeys: String, CodingKey {
            case secondsByDay, groupSecondsByDay, completions, sessions
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            secondsByDay = try container.decodeIfPresent([String: [String: Double]].self, forKey: .secondsByDay) ?? [:]
            groupSecondsByDay = try container.decodeIfPresent([String: [String: Double]].self, forKey: .groupSecondsByDay) ?? [:]
            completions = try container.decodeIfPresent([Completion].self, forKey: .completions) ?? []
            sessions = try container.decodeIfPresent([Session].self, forKey: .sessions) ?? []
        }
    }

    /// A sample within this many seconds of the last session's end extends that session.
    private nonisolated static let sessionGap: TimeInterval = 5 * 60
    /// A superseded session shorter than this is not worth keeping.
    private nonisolated static let minimumSessionSeconds: TimeInterval = 60

    nonisolated static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    nonisolated static func date(fromDayKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    nonisolated static let fileName = "ListeningStatistics.json"
    /// Sessions and completions, beside `fileName` so a restore can replace both.
    nonisolated static let sessionsFileName = "ListeningSessions.json"

    nonisolated static func sessionsURL(besides statisticsURL: URL) -> URL {
        statisticsURL.deletingLastPathComponent().appendingPathComponent(sessionsFileName)
    }

    /// What the statistics file holds: the bounded day buckets.
    private struct Buckets: Codable {
        var secondsByDay: [String: [String: Double]]
        var groupSecondsByDay: [String: [String: Double]]
    }

    /// What the sessions file holds: the lists that grow without bound.
    private struct SessionsFile: Codable {
        var sessions: [Session]
        var completions: [Completion]
    }

    nonisolated static var defaultFileURL: URL {
        get throws {
            try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent(fileName)
        }
    }

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let clock: () -> TimeInterval
    @ObservationIgnored private let today: () -> Date
    @ObservationIgnored private let calendar: Calendar
    /// Observed. Increases when counters change in a way a screen should show (flush with seconds, completion, fixtures).
    private(set) var revision = 0
    @ObservationIgnored private(set) var counters: Counters
    /// Which plan group the playing episode comes from, set by AppRuntime from UpNextPlanner.
    @ObservationIgnored var playingGroupID: @MainActor () -> UUID? = { nil }
    @ObservationIgnored private var feedID: FeedID?
    @ObservationIgnored private var lastPosition: TimeInterval?
    @ObservationIgnored private var lastTime: TimeInterval?
    @ObservationIgnored private var playing = false
    @ObservationIgnored private var unflushedSeconds: TimeInterval = 0
    /// The sessions on disk lag the in-memory ones (a session is still growing).
    @ObservationIgnored private var sessionsDirty = false
    /// False after a failed sessions-file write: the statistics file then keeps carrying the sessions.
    @ObservationIgnored private var sessionsFileIsCurrent = true

    /// A nil `fileURL` keeps counters in memory only (tests and previews). Day buckets live in `fileURL`; sessions
    /// and completions in `ListeningSessions.json` beside it.
    init(
        fileURL: URL? = nil,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        today: @escaping () -> Date = Date.init,
        calendar: Calendar = .current
    ) {
        self.fileURL = fileURL
        self.clock = clock
        self.today = today
        self.calendar = calendar
        var loaded = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Counters.self, from: $0) } ?? Counters()
        var needsMigration = false
        if let fileURL {
            let sessionsURL = Self.sessionsURL(besides: fileURL)
            if let file = (try? Data(contentsOf: sessionsURL))
                .flatMap({ try? JSONDecoder().decode(SessionsFile.self, from: $0) }) {
                // The statistics file also carries them after a restore, or while a sessions write was failing.
                // Keep the newer copy; a tie goes to the sessions file.
                let own = Self.newest(sessions: loaded.sessions, completions: loaded.completions)
                let separate = Self.newest(sessions: file.sessions, completions: file.completions)
                if let own, own > (separate ?? .distantPast) {
                    needsMigration = true
                } else {
                    loaded.sessions = file.sessions
                    loaded.completions = file.completions
                }
            } else {
                // A pre-split file or a restored backup carries them; the next bucket write would drop them.
                needsMigration = !loaded.sessions.isEmpty || !loaded.completions.isEmpty
            }
        }
        counters = loaded
        if needsMigration { persistSessions() }
    }

    func secondsListened(to feedID: FeedID) -> TimeInterval {
        counters.secondsByDay.values.reduce(0) { $0 + ($1[feedID.rawValue] ?? 0) }
    }

    func begin(feedID: FeedID, position: TimeInterval) {
        flush()
        self.feedID = feedID
        lastPosition = position
        lastTime = clock()
        playing = false
    }

    /// Media progress proves playback happened; elapsed monotonic time bounds jumps and speed changes.
    func observe(position: TimeInterval, playing nextPlaying: Bool, rate: Double) {
        let time = clock()
        if let feedID, let lastPosition, let lastTime, playing,
           position.isFinite, position >= 0, rate.isFinite, rate > 0 {
            let elapsed = max(0, time - lastTime)
            let progress = max(0, position - lastPosition)
            let listened = min(elapsed, progress / rate)
            if listened > 0 {
                record(listened: listened, feedID: feedID)
                unflushedSeconds += listened
                if unflushedSeconds >= 10 { flush(boundary: false) }
            }
        }
        lastPosition = position.isFinite ? position : nil
        lastTime = time
        playing = nextPlaying
    }

    /// A seek is not listening. Discard the position baseline until its completion callback.
    func suspendForSeek() {
        lastPosition = nil
        playing = false
        flush()
    }

    /// Writes everything that changed: the day buckets and, at this boundary (pause, seek, stop, background), the
    /// sessions. The periodic flush inside `observe` writes the buckets only.
    func flush() {
        flush(boundary: true)
    }

    private func flush(boundary: Bool) {
        if unflushedSeconds > 0 {
            unflushedSeconds = 0
            revision &+= 1
            persistBuckets()
        }
        if boundary, sessionsDirty { persistSessions() }
    }

    /// Counts one episode finished by playback on this iPhone. Its group is the one the feed's latest session played
    /// from: the completion is persisted after auto-advance, when the playing group may already be the next one's.
    func recordCompletion(feedID: FeedID) {
        let groupID = counters.sessions.last(where: { $0.feedID == feedID.rawValue })?.groupID
        counters.completions.append(Completion(date: today(), feedID: feedID.rawValue, groupID: groupID))
        revision &+= 1
        persistSessions()
    }

    #if DEBUG
    /// Seeds screens with fixed data. Writes nothing to disk.
    func replaceForFixtures(_ counters: Counters) {
        self.counters = counters
        revision &+= 1
    }
    #endif

    /// The day buckets: small and bounded, so they follow the 10 s flush. While the sessions file may be behind
    /// (a write to it failed) the statistics file carries the full counters, so the newest sessions and completions
    /// always exist somewhere; `init` prefers whichever copy is newer.
    private func persistBuckets() {
        guard let fileURL else { return }
        let data = sessionsFileIsCurrent
            ? try? JSONEncoder().encode(
                Buckets(secondsByDay: counters.secondsByDay, groupSecondsByDay: counters.groupSecondsByDay)
            )
            : try? JSONEncoder().encode(counters)
        guard let data else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Sessions and completions grow without bound, so they are written only when they change at a boundary.
    private func persistSessions() {
        guard let fileURL else { return }
        let sessionsURL = Self.sessionsURL(besides: fileURL)
        guard let data = try? JSONEncoder().encode(
            SessionsFile(sessions: counters.sessions, completions: counters.completions)
        ), (try? data.write(to: sessionsURL, options: .atomic)) != nil else {
            sessionsDirty = true
            sessionsFileIsCurrent = false
            // The sessions file is behind: put the full counters in the statistics file now.
            persistBuckets()
            return
        }
        sessionsDirty = false
        let wasBehind = !sessionsFileIsCurrent
        sessionsFileIsCurrent = true
        // Drop the extra copy the statistics file carried while the sessions file was behind.
        if wasBehind { persistBuckets() }
    }

    /// When the newest session or completion happened; nil without any.
    private nonisolated static func newest(sessions: [Session], completions: [Completion]) -> Date? {
        [sessions.last?.end, completions.last?.date].compactMap { $0 }.max()
    }

    private func record(listened: TimeInterval, feedID: FeedID) {
        let now = today()
        let day = Self.dayKey(now, calendar: calendar)
        let groupID = playingGroupID()?.uuidString
        counters.secondsByDay[day, default: [:]][feedID.rawValue, default: 0] += listened
        if let groupID {
            counters.groupSecondsByDay[day, default: [:]][groupID, default: 0] += listened
        }
        if var last = counters.sessions.last, last.feedID == feedID.rawValue, last.groupID == groupID,
           now.timeIntervalSince(last.end) <= Self.sessionGap {
            last.end = max(last.end, now)
            last.seconds += listened
            counters.sessions[counters.sessions.count - 1] = last
            // The growing session reaches disk at the next boundary flush.
            sessionsDirty = true
        } else {
            if let last = counters.sessions.last, last.seconds < Self.minimumSessionSeconds {
                counters.sessions.removeLast()
            }
            counters.sessions.append(Session(
                start: now.addingTimeInterval(-listened), end: now,
                feedID: feedID.rawValue, groupID: groupID, seconds: listened
            ))
            // The previous session just closed.
            persistSessions()
        }
    }
}
