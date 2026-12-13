import Foundation
import Observation
import FeedHouseCore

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
    /// Podcasts the listener turned auto-download on for, by `PodcastGUID`, with when they did (seconds since 1970).
    static let includedPodcastsKey = "downloads.autoDownloadIncludedPodcasts"
    /// Keeps the next episodes of Up Next downloaded.
    static let upNextKey = "downloads.upNext"
    /// Settings that follow the listener through iCloud (see `SyncedSettings`). Which episodes were
    /// auto-downloaded, and since when, stay per device like the downloads themselves: a new device starts
    /// counting from its own first run instead of fetching everything published since another device's.
    static let syncedKeys: Set<String> = [
        autoDownloadKey, wifiOnlyKey, chargingOnlyKey, playedCleanupKey, expiryKey, excludedPodcastsKey,
        includedPodcastsKey, upNextKey
    ]

    var autoDownload = false
    var autoDownloadSince: Date?
    var wifiOnly = true
    var chargingOnly = false
    var playedCleanup = PlayedDownloadCleanup.afterOneDay
    var expiry = DownloadExpiry.thirtyDays
    var excludedPodcasts: Set<String> = []
    var includedPodcasts: [String: Date] = [:]
    var downloadsUpNext = false

    init(
        autoDownload: Bool = false,
        autoDownloadSince: Date? = nil,
        wifiOnly: Bool = true,
        chargingOnly: Bool = false,
        playedCleanup: PlayedDownloadCleanup = .afterOneDay,
        expiry: DownloadExpiry = .thirtyDays,
        downloadsUpNext: Bool = false
    ) {
        self.autoDownload = autoDownload
        self.autoDownloadSince = autoDownloadSince
        self.wifiOnly = wifiOnly
        self.chargingOnly = chargingOnly
        self.playedCleanup = playedCleanup
        self.expiry = expiry
        self.downloadsUpNext = downloadsUpNext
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

    static func decodeIncludedPodcasts(_ data: Data?) -> [String: Date] {
        guard let data, let stored = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
        return stored.filter { $0.value.isFinite }.mapValues { Date(timeIntervalSince1970: $0) }
    }

    static func setIncludedPodcasts(_ podcasts: [String: Date], in defaults: UserDefaults) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(podcasts.mapValues(\.timeIntervalSince1970)) else { return }
        defaults.set(data, forKey: includedPodcastsKey)
    }

    /// The listener's choice for one podcast. `onWithoutChoice`: whether the podcast downloads with no choice of
    /// its own (a group's settings or the Settings switch).
    static func setAutoDownload(
        _ enabled: Bool, podcastGUID: String, onWithoutChoice: Bool,
        now: Date = Date(), in defaults: UserDefaults = .standard
    ) {
        var excluded = decodeExcludedPodcasts(defaults.data(forKey: excludedPodcastsKey))
        var included = decodeIncludedPodcasts(defaults.data(forKey: includedPodcastsKey))
        let (oldExcluded, oldIncluded) = (excluded, included)
        if enabled {
            excluded.remove(podcastGUID)
            if !onWithoutChoice, included[podcastGUID] == nil { included[podcastGUID] = now }
        } else {
            included.removeValue(forKey: podcastGUID)
            if onWithoutChoice { excluded.insert(podcastGUID) }
        }
        if excluded != oldExcluded { defaults.setSortedJSON(excluded, forKey: excludedPodcastsKey) }
        if included != oldIncluded { setIncludedPodcasts(included, in: defaults) }
    }

    init(defaults: UserDefaults) {
        autoDownload = defaults.bool(forKey: Self.autoDownloadKey)
        autoDownloadSince = defaults.object(forKey: Self.autoDownloadSinceKey) as? Date
        wifiOnly = defaults.object(forKey: Self.wifiOnlyKey) as? Bool ?? true
        chargingOnly = defaults.bool(forKey: Self.chargingOnlyKey)
        playedCleanup = defaults.string(forKey: Self.playedCleanupKey).flatMap(PlayedDownloadCleanup.init) ?? .afterOneDay
        expiry = defaults.string(forKey: Self.expiryKey).flatMap(DownloadExpiry.init) ?? .thirtyDays
        excludedPodcasts = Self.decodeExcludedPodcasts(defaults.data(forKey: Self.excludedPodcastsKey))
        includedPodcasts = Self.decodeIncludedPodcasts(defaults.data(forKey: Self.includedPodcastsKey))
        downloadsUpNext = defaults.bool(forKey: Self.upNextKey)
    }
}

/// The download settings of podcasts that belong to a group with its own downloads, folded across those groups.
/// They replace the global switch for exactly those podcasts (a podcast's own off still wins).
struct GroupDownloadOverrides: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        /// Some overriding group has auto-download on.
        var autoDownload: Bool
        /// The largest `keepLatest` of the overriding groups.
        var keepLatest: Int
        /// Every overriding group allows cellular; otherwise downloads wait for Wi-Fi.
        var allowsCellular: Bool
        /// The earliest `enabledAt` of the overriding groups.
        var since: Date
    }

    private(set) var entries: [FeedID: Entry] = [:]

    init() {}

    /// Followed podcasts only: a group may still list a GUID the listener stopped following.
    init(groups: [PodcastGroup], podcasts: [StoredPodcast]) {
        let overriding = groups.filter { $0.downloads != nil }
        guard !overriding.isEmpty else { return }
        let feeds = Dictionary(podcasts.map { ($0.podcastGUID, $0.feedID) }, uniquingKeysWith: { first, _ in first })
        for group in overriding {
            guard let settings = group.downloads else { continue }
            for guid in Set(group.podcastGUIDs) {
                guard let feedID = feeds[guid] else { continue }
                let keep = max(1, settings.keepLatest)
                if var entry = entries[feedID] {
                    entry.autoDownload = entry.autoDownload || settings.autoDownload
                    entry.keepLatest = max(entry.keepLatest, keep)
                    entry.allowsCellular = entry.allowsCellular && !settings.wifiOnly
                    entry.since = min(entry.since, settings.enabledAt)
                    entries[feedID] = entry
                } else {
                    entries[feedID] = Entry(
                        autoDownload: settings.autoDownload, keepLatest: keep,
                        allowsCellular: !settings.wifiOnly, since: settings.enabledAt
                    )
                }
            }
        }
    }

    var feedIDs: Set<FeedID> { Set(entries.keys) }
    var isEmpty: Bool { entries.isEmpty }
}

/// Pure decisions behind automatic downloads and cleanup.
enum DownloadAutomationPolicy {
    /// A feed that publishes a backlog at once gets only its newest few downloaded.
    static let maximumPerFeed = 3
    /// Storage-blocked downloads resume once this much more space has been freed.
    static let resumeFreedBytes: Int64 = 250 * 1024 * 1024
    /// Download Up Next keeps this many episodes of Up Next downloaded.
    static let upNextCount = 5

    static func mayDownloadAutomatically(
        _ preferences: DownloadPreferences, environment: MaintenanceEnvironmentSnapshot
    ) -> Bool {
        preferences.autoDownload && conditionsAllowDownloads(preferences, environment: environment)
    }

    /// Network, Wi-Fi only and charging, whatever the Settings switch says.
    static func conditionsAllowDownloads(
        _ preferences: DownloadPreferences, environment: MaintenanceEnvironmentSnapshot
    ) -> Bool {
        guard environment.networkSatisfied else { return false }
        if preferences.wifiOnly, environment.networkExpensive { return false }
        if preferences.chargingOnly, environment.power != .charging, environment.power != .full { return false }
        return true
    }

    /// Whether an overridden podcast may download now: its groups want it, the network is up (and not metered
    /// unless every group allows cellular), and the charging-only setting is met.
    static func mayDownloadAutomatically(
        _ entry: GroupDownloadOverrides.Entry,
        preferences: DownloadPreferences,
        environment: MaintenanceEnvironmentSnapshot
    ) -> Bool {
        guard entry.autoDownload, environment.networkSatisfied else { return false }
        if !entry.allowsCellular, environment.networkExpensive { return false }
        if preferences.chargingOnly, environment.power != .charging, environment.power != .full { return false }
        return true
    }

    /// For each feed in `feeds`, the newest `keepLatest` unlistened episodes published after the feed's cutoff that
    /// aren't downloaded, tracked or handled yet, newest first. Episodes that are downloaded already count toward
    /// `keepLatest`, so a feed never downloads more than it keeps.
    static func groupAutoDownloadCandidates(
        episodes: [StoredEpisode],
        feeds: [FeedID: GroupDownloadOverrides.Entry],
        handled: Set<EpisodeID>,
        tracked: Set<EpisodeID>
    ) -> [StoredEpisode] {
        guard !feeds.isEmpty else { return [] }
        let eligible = episodes.filter { episode in
            guard let entry = feeds[episode.id.feedID], let published = episode.publicationDate else { return false }
            return published > entry.since && !episode.isListened
        }
        let byFeed: [FeedID: [StoredEpisode]] = Dictionary(grouping: eligible, by: \.id.feedID)
        var candidates: [StoredEpisode] = []
        for (feedID, feedEpisodes) in byFeed {
            let newest: [StoredEpisode] = feedEpisodes.sorted { lhs, rhs in
                (lhs.publicationDate ?? .distantPast) > (rhs.publicationDate ?? .distantPast)
            }
            let kept = newest.prefix(feeds[feedID]?.keepLatest ?? 0)
            candidates += kept.filter { $0.download == nil && !handled.contains($0.id) && !tracked.contains($0.id) }
        }
        return candidates.sorted { lhs, rhs in
            (lhs.publicationDate ?? .distantPast) > (rhs.publicationDate ?? .distantPast)
        }
    }

    /// Played downloads of overridden podcasts that aren't among the podcast's latest `keepLatest` episodes, once
    /// they have been finished for the played setting's time (never with Never). The current episode and the
    /// ones in Up Next are never removed.
    static func groupPlayedCleanup(
        episodes: [StoredEpisode],
        overrides: GroupDownloadOverrides,
        downloadedAt: (EpisodeID) -> Date?,
        current: EpisodeID?,
        queued: Set<EpisodeID>,
        preferences: DownloadPreferences,
        now: Date
    ) -> [EpisodeID] {
        guard !overrides.isEmpty, let interval = preferences.playedCleanup.interval else { return [] }
        let overridden = episodes.filter { overrides.entries[$0.id.feedID] != nil }
        return Dictionary(grouping: overridden, by: \.id.feedID).flatMap { feedID, feedEpisodes -> [EpisodeID] in
            let keep = overrides.entries[feedID]?.keepLatest ?? 0
            let latest = Set(
                feedEpisodes
                    .sorted { ($0.publicationDate ?? .distantPast) > ($1.publicationDate ?? .distantPast) }
                    .prefix(keep).map(\.id)
            )
            return feedEpisodes.compactMap { episode in
                guard episode.download != nil, episode.isPlayed, episode.id != current,
                      !queued.contains(episode.id), !latest.contains(episode.id),
                      let finished = lastFinished(episode, downloadedAt: downloadedAt),
                      now.timeIntervalSince(finished) >= interval else { return nil }
                return episode.id
            }
        }
    }

    /// How a followed podcast downloads automatically; see `autoDownload`.
    enum PodcastAutoDownload: Equatable {
        case off
        /// Default settings; `since` nil means the Settings switch's own start date.
        case standard(since: Date?)
        case group(GroupDownloadOverrides.Entry)
    }

    /// The listener's choice for the podcast, then its group's download settings, then the Settings switch.
    static func autoDownload(
        podcastGUID: String, feedID: FeedID, preferences: DownloadPreferences, overrides: GroupDownloadOverrides
    ) -> PodcastAutoDownload {
        if preferences.excludedPodcasts.contains(podcastGUID) { return .off }
        if let entry = overrides.entries[feedID], entry.autoDownload { return .group(entry) }
        if autoDownloadsWithoutChoice(feedID: feedID, preferences: preferences, overrides: overrides) {
            return .standard(since: nil)
        }
        if let since = preferences.includedPodcasts[podcastGUID] { return .standard(since: since) }
        return .off
    }

    /// Whether the podcast downloads with no choice of its own (the group's or the Settings switch).
    static func autoDownloadsWithoutChoice(
        feedID: FeedID, preferences: DownloadPreferences, overrides: GroupDownloadOverrides
    ) -> Bool {
        overrides.entries[feedID].map(\.autoDownload) ?? preferences.autoDownload
    }

    /// Unlistened episodes published after their feed's cutoff, the newest `maximumPerFeed` per feed, that
    /// aren't downloaded, handled or tracked.
    static func autoDownloadCandidates(
        episodes: [StoredEpisode],
        feeds: [FeedID: Date],
        handled: Set<EpisodeID>,
        tracked: Set<EpisodeID>
    ) -> [StoredEpisode] {
        guard !feeds.isEmpty else { return [] }
        let eligible = episodes.filter { episode in
            guard let published = episode.publicationDate, let since = feeds[episode.id.feedID] else { return false }
            return published > since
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

    /// When an episode was last finished or listened to, falling back to its download.
    private static func lastFinished(_ episode: StoredEpisode, downloadedAt: (EpisodeID) -> Date?) -> Date? {
        [episode.listening.completedAt, episode.lastListenedAt].compactMap { $0 }.max() ?? downloadedAt(episode.id)
    }

    /// The first `upNextCount` episodes of Up Next that have no download yet and weren't handled or tracked.
    static func upNextCandidates(
        queue: [EpisodeID], downloaded: Set<EpisodeID>, handled: Set<EpisodeID>, tracked: Set<EpisodeID>
    ) -> [EpisodeID] {
        queue.prefix(upNextCount).filter {
            !downloaded.contains($0) && !handled.contains($0) && !tracked.contains($0)
        }
    }

    /// Downloads to remove under the cleanup settings. The current episode and the ones in Up Next are never
    /// removed. Played downloads go once finished for the played setting's time. Only downloads the app started
    /// (`automatic`) expire, counted from the later of the download and the last listen. Podcasts in `overridden`
    /// follow their groups' played cleanup (`groupPlayedCleanup`) instead of the played setting; the expiry
    /// still applies to them.
    static func expiredDownloads(
        episodes: [StoredEpisode],
        downloadedAt: (EpisodeID) -> Date?,
        current: EpisodeID?,
        queued: Set<EpisodeID>,
        automatic: Set<EpisodeID>,
        preferences: DownloadPreferences,
        now: Date,
        overridden: Set<FeedID> = []
    ) -> [EpisodeID] {
        episodes.compactMap { episode in
            guard episode.download != nil, episode.id != current, !queued.contains(episode.id) else { return nil }
            if episode.isPlayed, !overridden.contains(episode.id.feedID),
               let interval = preferences.playedCleanup.interval,
               let finished = lastFinished(episode, downloadedAt: downloadedAt),
               now.timeIntervalSince(finished) >= interval {
                return episode.id
            }
            if automatic.contains(episode.id), let interval = preferences.expiry.interval,
               let since = [downloadedAt(episode.id), episode.lastListenedAt].compactMap({ $0 }).max(),
               now.timeIntervalSince(since) >= interval {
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
    private let groups: GroupLibrary
    private let defaults: UserDefaults
    private let now: () -> Date
    private var environment = MaintenanceEnvironmentSnapshot()
    private var lastRun: Date?
    private var cleanup: Task<Void, Never>?
    /// Keeps the download settings in iCloud; owned here so it lives as long as the automation.
    var cloudSettings: CloudSettingsSync?
    private var preferences: DownloadPreferences
    private var defaultsObserver: NSObjectProtocol?
    /// The groups' overrides as last applied; a change in them runs the automation like a changed setting.
    private var overrides = GroupDownloadOverrides()

    static let minimumInterval: TimeInterval = 60

    init(
        library: LibraryStore,
        downloads: DownloadService,
        groups: GroupLibrary,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.library = library
        self.downloads = downloads
        self.groups = groups
        self.defaults = defaults
        self.now = now
        preferences = DownloadPreferences(defaults: defaults)
        // Download Settings writes through @AppStorage; a changed setting applies without waiting for maintenance.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.preferencesMayHaveChanged() }
        }
        overrides = currentOverrides()
        observeGroups()
        observeUpNext()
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

    private func currentOverrides() -> GroupDownloadOverrides {
        GroupDownloadOverrides(groups: groups.groups, podcasts: library.podcasts)
    }

    /// Group Settings changes the overrides without touching the download settings in user defaults, and a
    /// followed podcast joining or leaving a group changes which podcasts they cover.
    private func observeGroups() {
        withObservationTracking {
            _ = groups.groups
            _ = library.podcasts
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeGroups()
                let current = self.currentOverrides()
                guard current != self.overrides else { return }
                self.overrides = current
                self.run(force: true)
            }
        }
    }

    /// Up Next changes start downloads for the rows that just moved into its first few places.
    private func observeUpNext() {
        withObservationTracking {
            _ = library.queuedEpisodeIDs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeUpNext()
                self.startUpNextDownloads(DownloadPreferences(defaults: self.defaults))
            }
        }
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
        startUpNextDownloads(preferences)
        if environment.networkSatisfied {
            downloads.resumeStorageBlocked(minimumFreedBytes: DownloadAutomationPolicy.resumeFreedBytes)
        }
        removeExpiredDownloads(preferences, now: date)
    }

    private func startAutomaticDownloads(_ preferences: DownloadPreferences) {
        let overrides = currentOverrides()
        self.overrides = overrides
        let snapshot = library.snapshot
        let conditionsAllow = DownloadAutomationPolicy.conditionsAllowDownloads(preferences, environment: environment)
        var globalFeeds: [FeedID: Date] = [:]
        var groupFeeds: [FeedID: GroupDownloadOverrides.Entry] = [:]
        var storedSince = preferences.autoDownloadSince
        for podcast in snapshot.podcasts {
            switch DownloadAutomationPolicy.autoDownload(
                podcastGUID: podcast.podcastGUID, feedID: podcast.feedID,
                preferences: preferences, overrides: overrides
            ) {
            case .off:
                break
            case .standard(let since):
                guard conditionsAllow else { continue }
                if let since {
                    globalFeeds[podcast.feedID] = since
                } else if let stored = storedSince {
                    globalFeeds[podcast.feedID] = stored
                } else {
                    let date = now()
                    storedSince = date
                    defaults.set(date, forKey: DownloadPreferences.autoDownloadSinceKey)
                    globalFeeds[podcast.feedID] = date
                }
            case .group(let entry):
                if DownloadAutomationPolicy.mayDownloadAutomatically(
                    entry, preferences: preferences, environment: environment
                ) {
                    groupFeeds[podcast.feedID] = entry
                }
            }
        }
        guard !globalFeeds.isEmpty || !groupFeeds.isEmpty else { return }
        let episodeIDs = Set(snapshot.episodes.map(\.id))
        var handled = handledEpisodes().intersection(episodeIDs)
        let tracked = Set(downloads.items.keys)
        let candidates = DownloadAutomationPolicy.autoDownloadCandidates(
            episodes: snapshot.episodes, feeds: globalFeeds, handled: handled, tracked: tracked
        )
        for episode in candidates {
            downloads.start(episode, allowsCellular: !preferences.wifiOnly)
            handled.insert(episode.id)
        }
        var started = candidates.count
        let groupCandidates = DownloadAutomationPolicy.groupAutoDownloadCandidates(
            episodes: snapshot.episodes, feeds: groupFeeds, handled: handled, tracked: tracked
        )
        for episode in groupCandidates {
            downloads.start(episode, allowsCellular: groupFeeds[episode.id.feedID]?.allowsCellular ?? false)
            handled.insert(episode.id)
        }
        started += groupCandidates.count
        // Handled episodes aren't downloaded again after the listener removes them.
        storeHandledEpisodes(handled)
        if started > 0 {
            Diagnostics.log(.lifecycle, "auto-download started \(started)")
        }
    }

    /// Keeps the first episodes of Up Next downloaded while the listener asks for it.
    private func startUpNextDownloads(_ preferences: DownloadPreferences) {
        guard preferences.downloadsUpNext,
              DownloadAutomationPolicy.conditionsAllowDownloads(preferences, environment: environment) else { return }
        var handled = handledEpisodes()
        let candidates = DownloadAutomationPolicy.upNextCandidates(
            queue: library.session.queue, downloaded: Set(library.downloads.keys),
            handled: handled, tracked: Set(downloads.items.keys)
        )
        var started = 0
        for episodeID in candidates {
            guard let episode = library.episode(id: episodeID) else { continue }
            downloads.start(episode, allowsCellular: !preferences.wifiOnly)
            handled.insert(episodeID)
            started += 1
        }
        guard started > 0 else { return }
        storeHandledEpisodes(handled)
        Diagnostics.log(.lifecycle, "up next download started \(started)")
    }

    private func removeExpiredDownloads(_ preferences: DownloadPreferences, now date: Date) {
        let overrides = currentOverrides()
        guard cleanup == nil,
              preferences.playedCleanup != .never || preferences.expiry != .never
        else { return }
        let snapshot = library.snapshot
        let queued = Set(snapshot.queue)
        let downloadedAt: (EpisodeID) -> Date? = { [downloads] in downloads.downloadedAt($0) }
        var expired = DownloadAutomationPolicy.expiredDownloads(
            episodes: snapshot.episodes,
            downloadedAt: downloadedAt,
            current: snapshot.current,
            queued: queued,
            automatic: handledEpisodes(),
            preferences: preferences,
            now: date,
            overridden: overrides.feedIDs
        )
        let known = Set(expired)
        expired += DownloadAutomationPolicy.groupPlayedCleanup(
            episodes: snapshot.episodes, overrides: overrides, downloadedAt: downloadedAt,
            current: snapshot.current, queued: queued, preferences: preferences, now: date
        ).filter { !known.contains($0) }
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
