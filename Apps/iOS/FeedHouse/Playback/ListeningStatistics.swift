import Foundation
import FeedHouseCore

/// Actual listening time, kept on this device (and inside its iCloud backup, when enabled).
/// Seconds are bucketed by local calendar day and feed so later views can slice by period.
@MainActor
final class ListeningStatistics {
    struct Counters: Codable, Equatable, Sendable {
        /// "yyyy-MM-dd" → feed ID → seconds.
        var secondsByDay: [String: [String: Double]] = [:]
    }

    nonisolated static let fileName = "ListeningStatistics.json"

    nonisolated static var defaultFileURL: URL {
        get throws {
            try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent(fileName)
        }
    }

    private let fileURL: URL?
    private let clock: () -> TimeInterval
    private let today: () -> Date
    private let calendar: Calendar
    private(set) var counters: Counters
    private var feedID: FeedID?
    private var lastPosition: TimeInterval?
    private var lastTime: TimeInterval?
    private var playing = false
    private var unflushedSeconds: TimeInterval = 0

    /// A nil `fileURL` keeps counters in memory only (tests and previews).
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
        counters = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Counters.self, from: $0) } ?? Counters()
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
                counters.secondsByDay[dayKey(today()), default: [:]][feedID.rawValue, default: 0] += listened
                unflushedSeconds += listened
                if unflushedSeconds >= 10 { flush() }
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

    func flush() {
        guard unflushedSeconds > 0 else { return }
        unflushedSeconds = 0
        guard let fileURL, let data = try? JSONEncoder().encode(counters) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func dayKey(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}
