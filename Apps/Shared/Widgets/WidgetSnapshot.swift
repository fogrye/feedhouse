import Foundation
import OSLog

/// Widget kinds, shared by the apps (which reload them) and the widget extensions (which declare them).
enum WidgetKind {
    /// iPhone Home Screen: the current episode with play/pause, then the head of Up Next.
    static let upNext = "xyz.kuvshynov.FeedHouse.upNext"
    /// iPhone Home Screen: one chosen group's lineup with Play.
    static let group = "xyz.kuvshynov.FeedHouse.group"
    /// iPhone Lock Screen and Watch complications: the current episode's progress.
    static let nowPlaying = "xyz.kuvshynov.FeedHouse.nowPlaying"
    /// Watch complication: episodes downloaded to the Watch and ready offline.
    static let onWatch = "xyz.kuvshynov.FeedHouse.onWatch"
    /// iPhone Control Center / Action button controls.
    static let playPauseControl = "xyz.kuvshynov.FeedHouse.control.playPause"
    static let playGroupControl = "xyz.kuvshynov.FeedHouse.control.playGroup"
}

/// Everything a widget shows, written by the app into its App Group container and read by its widget extension.
/// It is small by construction (a few episodes and the group summaries), so widgets never open the library store.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Episode: Codable, Equatable, Sendable, Identifiable {
        /// `EpisodeID.rawValue`-style stable string; widgets only compare and display it.
        let id: String
        let title: String
        let podcastTitle: String
        /// The plan group the episode plays from, if any.
        let groupName: String?
        let duration: TimeInterval?
        /// File name of a pre-rendered thumbnail in `WidgetSnapshotStore.artworkDirectory`; nil when none.
        let artworkFile: String?
    }

    struct NowPlaying: Codable, Equatable, Sendable {
        let episode: Episode
        /// Position in the episode at `updatedAt`.
        let position: TimeInterval
        let isPlaying: Bool
        let rate: Double
        let updatedAt: Date
        /// Which device plays: widgets on the Watch show an iPhone glyph when it is the iPhone.
        let device: Device

        enum Device: String, Codable, Sendable { case phone, watch }

        /// When the episode would end if it kept playing; drives `ProgressView(timerInterval:)` and
        /// `Text(timerInterval:)` so a ring animates without timeline reloads. Nil when paused or duration unknown.
        var startDate: Date? {
            guard isPlaying, rate > 0 else { return nil }
            return updatedAt.addingTimeInterval(-position / rate)
        }

        var endDate: Date? {
            guard isPlaying, rate > 0, let duration = episode.duration, duration > position else { return nil }
            return updatedAt.addingTimeInterval((duration - position) / rate)
        }

        /// 0...1, at `date`, extrapolated while playing.
        func progress(at date: Date) -> Double {
            guard let duration = episode.duration, duration > 0 else { return 0 }
            let elapsed = isPlaying ? max(0, date.timeIntervalSince(updatedAt)) * rate : 0
            return min(1, max(0, (position + elapsed) / duration))
        }

        func remaining(at date: Date) -> TimeInterval? {
            guard let duration = episode.duration else { return nil }
            let elapsed = isPlaying ? max(0, date.timeIntervalSince(updatedAt)) * rate : 0
            return max(0, duration - position - elapsed) / max(rate, 0.01)
        }
    }

    struct Group: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        let name: String
        let count: Int
        let remaining: TimeInterval
        let nextPodcastTitle: String?
        let isInPlan: Bool
    }

    /// Watch only: what Keep on Apple Watch and manual downloads left ready offline.
    struct OnWatch: Codable, Equatable, Sendable {
        let count: Int
        let remaining: TimeInterval
        let next: Episode?
    }

    var nowPlaying: NowPlaying?
    /// Up Next after the current episode, in play order, at most `upNextLimit`.
    var upNext: [Episode]
    /// Total entries in Up Next (may exceed `upNext.count`) and their remaining time.
    var upNextCount: Int
    var upNextRemaining: TimeInterval
    /// Every group, in Library order.
    var groups: [Group]
    var onWatch: OnWatch?

    static let upNextLimit = 5
    static let empty = WidgetSnapshot(
        nowPlaying: nil, upNext: [], upNextCount: 0, upNextRemaining: 0, groups: [], onWatch: nil
    )
}

/// The App Group container both a widget extension and its app read. The group comes from the `FeedHouseAppGroup`
/// Info.plist key (`group.$(FEEDHOUSE_BUNDLE_ID)` on iPhone, `group.$(FEEDHOUSE_BUNDLE_ID).watchkitapp` on the
/// Watch), so QA builds use their own.
enum WidgetSnapshotStore {
    static let groupIdentifier = Bundle.main.object(forInfoDictionaryKey: "FeedHouseAppGroup") as? String

    static var container: URL? {
        groupIdentifier.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }

    static var snapshotURL: URL? { container?.appending(path: "widget-snapshot.json") }
    static var artworkDirectory: URL? { container?.appending(path: "WidgetArtwork", directoryHint: .isDirectory) }

    static func read() -> WidgetSnapshot {
        guard let url = snapshotURL, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
        else { return .empty }
        return snapshot
    }

    /// Writes atomically; returns false when there is no container or the write failed, and says which in the
    /// unified log (category `widgets`): a silent failure here leaves every widget on its last snapshot.
    @discardableResult
    static func write(_ snapshot: WidgetSnapshot) -> Bool {
        guard let url = snapshotURL else {
            log.error("widget snapshot not written: no App Group container for \(groupIdentifier ?? "no group", privacy: .public)")
            return false
        }
        do {
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            return true
        } catch {
            log.error("widget snapshot not written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "FeedHouse", category: "widgets")

    static func artworkURL(_ file: String?) -> URL? {
        guard let file else { return nil }
        return artworkDirectory?.appending(path: file)
    }
}

/// The iPhone → Watch complication push: `WCSession.transferCurrentComplicationUserInfo([key: data])`, where data
/// is a JSON-encoded `WidgetSnapshot.NowPlaying?` (`null` once nothing is current). Budgeted (~50 a day), so the
/// iPhone sends it only when the episode, play/pause or rate changes, never for clock ticks.
enum WidgetComplicationPush {
    static let key = "widgetNowPlaying"
}
