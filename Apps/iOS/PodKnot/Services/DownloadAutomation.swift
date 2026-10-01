import Foundation
import Observation
import PodKnotCore

/// How long a played episode keeps its download.
enum PlayedDownloadCleanup: String, CaseIterable, Identifiable, Sendable {
    case never, immediately, afterOneDay, afterOneWeek

    var id: Self { self }

    var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .immediately: 0
        case .afterOneDay: 24 * 60 * 60
        case .afterOneWeek: 7 * 24 * 60 * 60
        }
    }

    var label: String {
        switch self {
        case .never: "Never"
        case .immediately: "Immediately"
        case .afterOneDay: "After 1 day"
        case .afterOneWeek: "After 1 week"
        }
    }
}

/// How long any download is kept, played or not.
enum DownloadExpiry: String, CaseIterable, Identifiable, Sendable {
    case never, sevenDays, thirtyDays, ninetyDays

    var id: Self { self }

    var interval: TimeInterval? {
        switch self {
        case .never: nil
        case .sevenDays: 7 * 24 * 60 * 60
        case .thirtyDays: 30 * 24 * 60 * 60
        case .ninetyDays: 90 * 24 * 60 * 60
        }
    }

    var label: String {
        switch self {
        case .never: "Never"
        case .sevenDays: "7 days"
        case .thirtyDays: "30 days"
        case .ninetyDays: "90 days"
        }
    }
}

/// Download settings, stored in user defaults so Download Settings can bind them with `@AppStorage`.
struct DownloadPreferences: Equatable, Sendable {
    static let autoDownloadKey = "downloads.autoDownload"
    /// Only episodes published after auto-download was turned on are downloaded automatically.
    static let autoDownloadSinceKey = "downloads.autoDownloadSince"
    static let wifiOnlyKey = "downloads.wifiOnly"
    static let chargingOnlyKey = "downloads.chargingOnly"
    static let playedCleanupKey = "downloads.playedCleanup"
    static let expiryKey = "downloads.expiry"
    static let handledKey = "downloads.autoDownloadHandled"
    /// Podcasts left out of automatic downloads, by `PodcastGUID` so the choice means the same on every device.
    static let excludedPodcastsKey = "downloads.autoDownloadExcludedPodcasts"
    /// Settings that follow the listener through iCloud (see `SyncedSettings`). Which episodes were
    /// auto-downloaded, and since when, stay per device like the downloads themselves: a new device starts
    /// counting from its own first run instead of fetching everything published since another device's.
    static let syncedKeys: Set<String> = [
        autoDownloadKey, wifiOnlyKey, chargingOnlyKey, playedCleanupKey, expiryKey, excludedPodcastsKey
    ]

    var autoDownload = false
    var autoDownloadSince: Date?
    var wifiOnly = true
    var chargingOnly = false
    var playedCleanup = PlayedDownloadCleanup.afterOneDay
    var expiry = DownloadExpiry.thirtyDays
    var excludedPodcasts: Set<String> = []

    init(
        autoDownload: Bool = false,
        autoDownloadSince: Date? = nil,
        wifiOnly: Bool = true,
        chargingOnly: Bool = false,
        playedCleanup: PlayedDownloadCleanup = .afterOneDay,
        expiry: DownloadExpiry = .thirtyDays
    ) {
        self.autoDownload = autoDownload
        self.autoDownloadSince = autoDownloadSince
        self.wifiOnly = wifiOnly
        self.chargingOnly = chargingOnly
        self.playedCleanup = playedCleanup
        self.expiry = expiry
    }

    /// Turning auto-download on starts from now, so the back catalogue isn't downloaded.
    static func setAutoDownload(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        if enabled, !defaults.bool(forKey: autoDownloadKey) {
            defaults.set(Date(), forKey: autoDownloadSinceKey)
        }
        defaults.set(enabled, forKey: autoDownloadKey)
    }

    static func decodeExcludedPodcasts(_ data: Data?) -> Set<String> {
        guard let data, let podcasts = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(podcasts)
    }

    static func setAutoDownload(_ enabled: Bool, podcastGUID: String, in defaults: UserDefaults = .standard) {
        var podcasts = decodeExcludedPodcasts(defaults.data(forKey: excludedPodcastsKey))
        if enabled { podcasts.remove(podcastGUID) } else { podcasts.insert(podcastGUID) }
        defaults.set(try? JSONEncoder().encode(podcasts.sorted()), forKey: excludedPodcastsKey)
    }

    init(defaults: UserDefaults) {
        autoDownload = defaults.bool(forKey: Self.autoDownloadKey)
        autoDownloadSince = defaults.object(forKey: Self.autoDownloadSinceKey) as? Date
        wifiOnly = defaults.object(forKey: Self.wifiOnlyKey) as? Bool ?? true
        chargingOnly = defaults.bool(forKey: Self.chargingOnlyKey)
        playedCleanup = defaults.string(forKey: Self.playedCleanupKey).flatMap(PlayedDownloadCleanup.init) ?? .afterOneDay
        expiry = defaults.string(forKey: Self.expiryKey).flatMap(DownloadExpiry.init) ?? .thirtyDays
        excludedPodcasts = Self.decodeExcludedPodcasts(defaults.data(forKey: Self.excludedPodcastsKey))
    }
}

/// Pure decisions behind automatic downloads and cleanup.
enum DownloadAutomationPolicy {
    /// A feed that publishes a backlog at once gets only its newest few downloaded.
    static let maximumPerFeed = 3
    /// Storage-blocked downloads resume once this much more space has been freed.
    static let resumeFreedBytes: Int64 = 250 * 1024 * 1024

    static func mayDownloadAutomatically(
        _ preferences: DownloadPreferences, environment: MaintenanceEnvironmentSnapshot
    ) -> Bool {
        guard preferences.autoDownload, environment.networkSatisfied else { return false }
        if preferences.wifiOnly, environment.networkExpensive { return false }
        if preferences.chargingOnly, environment.power != .charging, environment.power != .full { return false }
        return true
    }

    /// Followed podcasts the listener hasn't left out of automatic downloads.
    static func autoDownloadFeeds(_ podcasts: [StoredPodcast], excluding excluded: Set<String>) -> Set<FeedID> {
        Set(podcasts.filter { !excluded.contains($0.podcastGUID) }.map(\.feedID))
    }

    static func autoDownloadCandidates(
        episodes: [StoredEpisode],
        followedFeeds: Set<FeedID>,
        since: Date,
        handled: Set<EpisodeID>,
        tracked: Set<EpisodeID>
    ) -> [StoredEpisode] {
        let eligible = episodes.filter { episode in
            guard let published = episode.publicationDate else { return false }
            return published > since
                && followedFeeds.contains(episode.id.feedID)
                && !episode.isListened
                && episode.download == nil
                && !handled.contains(episode.id)
                && !tracked.contains(episode.id)
        }
        return Dictionary(grouping: eligible, by: \.id.feedID).values.flatMap { feedEpisodes in
            feedEpisodes
                .sorted { ($0.publicationDate ?? .distantPast) > ($1.publicationDate ?? .distantPast) }
                .prefix(maximumPerFeed)
        }
        .sorted { ($0.publicationDate ?? .distantPast) > ($1.publicationDate ?? .distantPast) }
    }

    /// Downloads to remove under the cleanup settings. The current episode is never removed; queued
    /// episodes only lose their download once played.
    static func expiredDownloads(
        episodes: [StoredEpisode],
        downloadedAt: (EpisodeID) -> Date?,
        current: EpisodeID?,
        queued: Set<EpisodeID>,
        preferences: DownloadPreferences,
        now: Date
    ) -> [EpisodeID] {
        episodes.compactMap { episode in
            guard episode.download != nil, episode.id != current else { return nil }
            // Played episodes count from completion; one without a recorded completion counts from its last
            // listen, or failing that from its download.
            if episode.isPlayed, let interval = preferences.playedCleanup.interval,
               let playedAt = episode.listening.completedAt ?? episode.lastListenedAt ?? downloadedAt(episode.id),
               now.timeIntervalSince(playedAt) >= interval {
                return episode.id
            }
            if !queued.contains(episode.id), let interval = preferences.expiry.interval,
               let downloaded = downloadedAt(episode.id), now.timeIntervalSince(downloaded) >= interval {
                return episode.id
            }
            return nil
        }
    }
}

/// Starts automatic downloads, resumes storage-blocked ones and applies cleanup. Maintenance calls it on each
/// scheduling opportunity (power/network changes, foreground) and feed refresh calls it after new episodes land.
@MainActor
final class DownloadAutomation {
    private let library: LibraryStore
    private let downloads: DownloadService
    private let defaults: UserDefaults
    private let now: () -> Date
    private var environment = MaintenanceEnvironmentSnapshot()
    private var lastRun: Date?
    private var cleanup: Task<Void, Never>?
    /// Keeps the download settings in iCloud; owned here so it lives as long as the automation.
    var cloudSettings: CloudSettingsSync?
    private var preferences: DownloadPreferences
    private var defaultsObserver: NSObjectProtocol?

    static let minimumInterval: TimeInterval = 60

    init(
        library: LibraryStore,
        downloads: DownloadService,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.library = library
        self.downloads = downloads
        self.defaults = defaults
        self.now = now
        preferences = DownloadPreferences(defaults: defaults)
        // Download Settings writes through @AppStorage; a changed setting applies without waiting for maintenance.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.preferencesMayHaveChanged() }
        }
    }

    isolated deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        cleanup?.cancel()
    }

    private func preferencesMayHaveChanged() {
        let current = DownloadPreferences(defaults: defaults)
        guard current != preferences else { return }
        preferences = current
        run(force: true)
    }

    func environmentChanged(_ environment: MaintenanceEnvironmentSnapshot) {
        let changed = environment != self.environment
        self.environment = environment
        run(force: changed)
    }

    func feedsRefreshed() {
        run(force: true)
    }

    func run(force: Bool = false) {
        let date = now()
        guard force || lastRun.map({ date.timeIntervalSince($0) >= Self.minimumInterval }) ?? true else { return }
        lastRun = date
        preferences = DownloadPreferences(defaults: defaults)
        startAutomaticDownloads(preferences)
        if environment.networkSatisfied {
            downloads.resumeStorageBlocked(minimumFreedBytes: DownloadAutomationPolicy.resumeFreedBytes)
        }
        removeExpiredDownloads(preferences, now: date)
    }

    private func startAutomaticDownloads(_ preferences: DownloadPreferences) {
        guard DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment) else { return }
        let since: Date
        if let stored = preferences.autoDownloadSince {
            since = stored
        } else {
            since = now()
            defaults.set(since, forKey: DownloadPreferences.autoDownloadSinceKey)
        }
        let snapshot = library.snapshot
        let episodeIDs = Set(snapshot.episodes.map(\.id))
        var handled = handledEpisodes().intersection(episodeIDs)
        let candidates = DownloadAutomationPolicy.autoDownloadCandidates(
            episodes: snapshot.episodes,
            followedFeeds: DownloadAutomationPolicy.autoDownloadFeeds(
                snapshot.podcasts, excluding: preferences.excludedPodcasts
            ),
            since: since,
            handled: handled,
            tracked: Set(downloads.items.keys)
        )
        for episode in candidates {
            downloads.start(episode, allowsCellular: !preferences.wifiOnly)
            handled.insert(episode.id)
        }
        // Handled episodes aren't downloaded again after the listener removes them.
        storeHandledEpisodes(handled)
        if !candidates.isEmpty {
            Diagnostics.log(.lifecycle, "auto-download started \(candidates.count)")
        }
    }

    private func removeExpiredDownloads(_ preferences: DownloadPreferences, now date: Date) {
        guard cleanup == nil, preferences.playedCleanup != .never || preferences.expiry != .never else { return }
        let snapshot = library.snapshot
        let expired = DownloadAutomationPolicy.expiredDownloads(
            episodes: snapshot.episodes,
            downloadedAt: { [downloads] in downloads.downloadedAt($0) },
            current: snapshot.current,
            queued: Set(snapshot.queue),
            preferences: preferences,
            now: date
        )
        guard !expired.isEmpty else { return }
        Diagnostics.log(.lifecycle, "download cleanup removing \(expired.count)")
        cleanup = Task { @MainActor [weak self, downloads] in
            for episodeID in expired { await downloads.remove(episodeID) }
            self?.cleanup = nil
        }
    }

    private func handledEpisodes() -> Set<EpisodeID> {
        guard let data = defaults.data(forKey: DownloadPreferences.handledKey),
              let ids = try? JSONDecoder().decode([EpisodeID].self, from: data) else { return [] }
        return Set(ids)
    }

    private func storeHandledEpisodes(_ ids: Set<EpisodeID>) {
        guard let data = try? JSONEncoder().encode(Array(ids)) else { return }
        defaults.set(data, forKey: DownloadPreferences.handledKey)
    }
}
