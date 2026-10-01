#if DEBUG
import Foundation
import PodKnotCore

// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
enum UITestFixtureCatalog {
    enum Scenario: String {
        case emptyLibrary
        case populated
        case playerPaused
        case playerChapters
        case buffering
        case playbackFailure
        case unknownDuration
        case directorySearch
        case searchNoResults
        case directoryFailure
        case rssFailure
        case alreadyFollowing
        case missingArtwork
        case downloadFailure
        case storageFull
        case offlineDownloaded
        case offlineUnavailable
        case syncMerge
        case syncStress
    }

    static var currentScenario: Scenario? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PODKNOT_UI_TESTING"] == "1" else {
            return nil
        }
        return Scenario(rawValue: environment["PODKNOT_SCENARIO"] ?? "")
    }

    static var resetsState: Bool {
        ProcessInfo.processInfo.environment["PODKNOT_RESET_STATE"] == "1"
    }

    private static var hasManyEpisodesFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--podknot-many-episodes")
    }
    private static let saveDelayControl = FixtureSaveDelayControl()

    private static var delaysLibrarySave: Bool {
        ProcessInfo.processInfo.arguments.contains("--podknot-delay-library-save")
    }
    private static var hasSyncStressFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--podknot-sync-stress")
    }
    private static func makeLibrarySaveHook() -> (@Sendable () throws -> Void)? {
        guard delaysLibrarySave else { return nil }
        let control = saveDelayControl
        return { control.delayFirstPostSeedSave() }
    }

    static var usesConnectedGPodderFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--podknot-gpodder-connected")
    }

    private static var requestServerURL: URL? {
        ProcessInfo.processInfo.environment["PODKNOT_GPO_SERVER_URL"].flatMap(URL.init(string:))
    }

    @MainActor
    static func makeGPodderSyncService(
        for scenario: Scenario,
        libraryStore: LibraryStore,
        playbackController: PlaybackController
    ) throws -> GPodderSyncService {
        let defaultsSuiteName = "xyz.kuvshynov.PodKnot.UITests.\(scenario.rawValue).gpodder"
        let secretSuiteName = "\(defaultsSuiteName).secrets"
        let defaults = UserDefaults(suiteName: defaultsSuiteName)
        let secrets = FixtureGPodderSecrets(suiteName: secretSuiteName)
        let directory = try fixtureDirectory(for: scenario).appendingPathComponent("GPodder", isDirectory: true)
        if resetsState {
            defaults?.removePersistentDomain(forName: defaultsSuiteName)
            secrets.reset()
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        defaults?.set("podknot-ui-test-device", forKey: "gpodder.deviceID")
        if let requestServerURL {
            defaults?.set(requestServerURL.absoluteString, forKey: "gpodder.serverURL")
            defaults?.set("ui-request-user", forKey: "gpodder.username")
        }
        if requestServerURL != nil || usesConnectedGPodderFixture {
            try secrets.setIfMissing("ui-request-password", for: "password")
        }
        let stateStore = GPodderStateStore(
            defaultsSuiteName: defaultsSuiteName,
            secrets: secrets,
            directory: directory
        )
        if requestServerURL != nil {
            return GPodderSyncService(
                libraryStore: libraryStore, playbackController: playbackController, stateStore: stateStore
            )
        }
        guard usesConnectedGPodderFixture else {
            return GPodderSyncService(
                libraryStore: libraryStore, playbackController: playbackController, stateStore: stateStore
            )
        }
        return GPodderSyncService(
            fixtureConfiguration: GPodderConfiguration(
                serverURL: URL(string: "https://podcasts.example.net")!,
                username: "yurii",
                deviceID: "podknot-ui-test-device"
            ),
            lastSuccessfulSync: Date(timeIntervalSince1970: 1_789_992_000),
            libraryStore: libraryStore,
            playbackController: playbackController,
            stateStore: stateStore
        )
    }

    private final class FixtureGPodderSecrets: GPodderSecretStoring, @unchecked Sendable {
        private let suiteName: String
        private let defaults: UserDefaults

        init(suiteName: String) {
            self.suiteName = suiteName
            defaults = UserDefaults(suiteName: suiteName)!
        }

        func value(for key: String) throws -> String? {
            defaults.string(forKey: key)
        }

        func set(_ value: String, for key: String) throws {
            defaults.set(value, forKey: key)
        }

        func removeValue(for key: String) throws {
            defaults.removeObject(forKey: key)
        }

        func keys(withPrefix prefix: String) throws -> [String] {
            defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.sorted()
        }

        func reset() {
            defaults.removePersistentDomain(forName: suiteName)
        }

        func setIfMissing(_ value: String, for key: String) throws {
            if try self.value(for: key) == nil {
                try set(value, for: key)
            }
        }
    }

    private static let longChapterDuration: TimeInterval = 37_380

    static var playerChapters: [Chapter] {
        if ProcessInfo.processInfo.arguments.contains("--podknot-many-chapters") {
            return (0 ..< 24).map { index in
                Chapter(
                    title: "Field notes \(index + 1): mapping the latest signals and landmarks",
                    startTime: TimeInterval(index * 80)
                )
            }
        }
        let longTimes = ProcessInfo.processInfo.arguments.contains("--podknot-long-chapter-times")
        let closingTitle = ProcessInfo.processInfo.arguments.contains("--podknot-long-chapter-title")
            ? "Closing notes on the quiet signals we followed through the forest and across the map, "
                + "including every landmark, conversation, and unexpected turn that brought us back home"
            : "Closing notes"
        return [
            Chapter(title: "Opening map", startTime: 0),
            Chapter(title: "Designing for focus", startTime: 330),
            Chapter(title: "Forest signals", startTime: 650),
            Chapter(title: "Quiet infrastructure", startTime: 980),
            Chapter(title: "Returning home", startTime: longTimes ? 4_271 : 1_310),
            Chapter(title: closingTitle, startTime: longTimes ? 36_660 : 1_640)
        ]
    }

    @MainActor
    static func makeLibraryStore(for scenario: Scenario) async throws -> LibraryStore {
        let directory = try fixtureDirectory(for: scenario)
        if resetsState {
            UserDefaults.standard.removeObject(forKey: "podknot.theme")
            UserDefaults.standard.removeObject(forKey: DurationDisplayStyle.storageKey)
            UserDefaults.standard.removeObject(forKey: PlaybackPreferences.showTotalDurationKey)
            UserDefaults.standard.removeObject(forKey: PlaybackPreferences.defaultRateKey)
            UserDefaults.standard.removeObject(forKey: PlaybackPreferences.customRateKey)
            UserDefaults.standard.removeObject(forKey: ICloudBackupService.enabledKey)
            UserDefaults.standard.removeObject(forKey: AddPodcastViewModel.recentSearchesKey)
            for key in [
                DownloadPreferences.autoDownloadKey, DownloadPreferences.autoDownloadSinceKey,
                DownloadPreferences.wifiOnlyKey, DownloadPreferences.chargingOnlyKey,
                DownloadPreferences.playedCleanupKey, DownloadPreferences.expiryKey,
                DownloadPreferences.handledKey, DownloadPreferences.excludedPodcastsKey,
                NotificationPreferences.enabledPodcastsKey
            ] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            if ProcessInfo.processInfo.arguments.contains("--podknot-minutes-duration") {
                UserDefaults.standard.set(
                    DurationDisplayStyle.minutes.rawValue,
                    forKey: DurationDisplayStyle.storageKey
                )
            } else if ProcessInfo.processInfo.arguments.contains("--podknot-hours-duration") {
                UserDefaults.standard.set(
                    DurationDisplayStyle.hoursMinutesSeconds.rawValue,
                    forKey: DurationDisplayStyle.storageKey
                )
            }
        }
        if resetsState {
            saveDelayControl.reset()
        }
        if resetsState, FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saveHook = makeLibrarySaveHook()
        return try await LibraryStore.open(
            storeURL: directory.appendingPathComponent("Library.store"),
            saveHook: saveHook
        )
    }

    static func downloadsDirectory(for scenario: Scenario) throws -> URL {
        try fixtureDirectory(for: scenario).appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Saved transcripts stay with the scenario so a reset clears them; speech models are shared across scenarios.
    static func transcriptsDirectory(for scenario: Scenario) throws -> URL {
        try fixtureDirectory(for: scenario).appendingPathComponent("Transcripts", isDirectory: true)
    }

    static func fixtureDirectory(for scenario: Scenario) throws -> URL {
        let directory = try FileManager.default
            .url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            .appendingPathComponent("PodKnotUITests", isDirectory: true)
            .appendingPathComponent(scenario.rawValue, isDirectory: true)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor
    static func seed(_ scenario: Scenario, into store: LibraryStore) async throws {
        if ProcessInfo.processInfo.arguments.contains("--podknot-history-stress") {
            try await seedHistoryStress(into: store)
        }
        switch scenario {
        case .populated, .playerPaused, .playerChapters, .buffering, .playbackFailure, .unknownDuration,
                .alreadyFollowing, .downloadFailure, .storageFull, .offlineDownloaded, .offlineUnavailable,
                .syncMerge:
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--podknot-library-date-order") {
                _ = try await store.follow(missingArtworkPodcast)
                _ = try await store.follow(localOnlyPodcast)
            }
            let outcome = try await store.follow(atlas(for: scenario))
            let feedID: FeedID
            switch outcome {
            case .followed(let id), .alreadyFollowing(let id):
                feedID = id
            }
            let current = EpisodeID(feedID: feedID, guid: "atlas-001")
            if scenario == .populated || scenario == .playerPaused || scenario == .playerChapters ||
                scenario == .buffering || scenario == .playbackFailure || scenario == .unknownDuration ||
                scenario == .offlineDownloaded || scenario == .syncMerge {
                // Near-end means the media actually finished; the queue only advances after a real end.
                let nearEnd = scenario == .populated
                    && ProcessInfo.processInfo.arguments.contains("--podknot-near-end")
                try await seedPlayback(
                    current,
                    position: nearEnd
                        ? 1978.5
                        : scenario == .playerPaused || scenario == .playerChapters ||
                            scenario == .offlineDownloaded || scenario == .syncMerge
                            ? 768 : 0,
                    reason: nearEnd ? .ended : .pause,
                    in: store
                )
            }
            if scenario == .populated || scenario == .offlineDownloaded ||
                scenario == .syncMerge {
                let queue = ProcessInfo.processInfo.arguments.contains("--podknot-scroll-queue")
                    ? (2 ... 9).map {
                        EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", $0))
                    }
                    : [
                        EpisodeID(feedID: feedID, guid: "atlas-002"),
                        EpisodeID(feedID: feedID, guid: "atlas-003")
                    ]
                try await store.setQueue(queue)
            }
            if scenario == .syncMerge {
                try await store.setPlayed(EpisodeID(feedID: feedID, guid: "atlas-004"), isPlayed: true)
                _ = try await store.follow(localOnlyPodcast)
            }
            if hasManyEpisodesFixture {
                try await store.setPlayed(EpisodeID(feedID: feedID, guid: "atlas-003"), isPlayed: true)
            }
            if ProcessInfo.processInfo.arguments.contains("--podknot-home-releases"),
               !hasManyEpisodesFixture {
                let oldestNumber = Int(ProcessInfo.processInfo.environment["PODKNOT_BADGE_EPISODES"] ?? "") ?? 3
                try await store.setPlayed(
                    EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", oldestNumber)),
                    isPlayed: true
                )
            }
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--podknot-home-recent-listening") {
                for number in [1, 2, 4, 5] {
                    try await seedPlayback(
                        EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", number)),
                        position: TimeInterval(number * 60),
                        in: store
                    )
                }
            }
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--podknot-catch-up-queue") {
                try await store.setQueue([
                    EpisodeID(feedID: feedID, guid: "atlas-003"),
                    EpisodeID(feedID: feedID, guid: "atlas-002")
                ])
            }
            if hasManyEpisodesFixture,
               ProcessInfo.processInfo.arguments.contains("--podknot-catch-up-older-listened") {
                try await seedPlayback(
                    EpisodeID(feedID: feedID, guid: "atlas-005"),
                    position: 300,
                    in: store
                )
            }
        case .syncStress:
            if hasSyncStressFixture {
                for podcast in await makeStressPodcasts() {
                    _ = try await store.follow(podcast)
                }
            }

        case .missingArtwork:
            let outcome = try await store.follow(missingArtworkPodcast)
            let feedID: FeedID
            switch outcome {
            case .followed(let id), .alreadyFollowing(let id):
                feedID = id
            }
            try await seedPlayback(
                EpisodeID(feedID: feedID, guid: "no-art-001"),
                position: 0,
                in: store
            )

        case .emptyLibrary, .directorySearch, .searchNoResults, .directoryFailure, .rssFailure:
            break
        }
        if delaysLibrarySave {
            saveDelayControl.armAfterSeeding()
        }
    }

    @MainActor
    private static func seedPlayback(
        _ episodeID: EpisodeID,
        position: TimeInterval,
        reason: PlaybackCheckpointReason = .pause,
        in store: LibraryStore
    ) async throws {
        guard let selection = try await store.selectPlaybackEpisode(episodeID) else { return }
        guard position > 0 else { return }
        let metadata = PlaybackSessionMetadata(
            queue: store.snapshot.queue,
            rate: store.snapshot.rate,
            sleepDeadline: store.snapshot.sleepDeadline,
            sleepEndEpisode: store.snapshot.sleepEndEpisode
        )
        try await store.enqueuePlaybackCheckpoint(
            PlaybackCheckpoint(
                token: selection.token,
                position: position,
                mediaDuration: nil,
                occurredAt: Date(),
                reason: reason
            ),
            metadata: metadata
        ).value
    }

    @MainActor
    static func configure(
        _ downloads: DownloadService,
        for scenario: Scenario,
        store: LibraryStore
    ) async throws {
        guard let episode = store.snapshot.episodes.first(where: { $0.id.guid == "atlas-001" }) else {
            return
        }

        switch scenario {
        case .downloadFailure:
            try await downloads.applyFixture(.failed(.transport(message: "Offline")), to: episode)
        case .storageFull:
            try await downloads.applyFixture(.failed(.storageFull), to: episode)
        case .offlineDownloaded, .syncMerge:
            try await downloads.applyFixture(.downloaded(Data("offline fixture audio".utf8)), to: episode)
        case .offlineUnavailable:
            try await downloads.applyFixture(.failed(.transport(message: "Offline")), to: episode)
        case .emptyLibrary, .populated, .playerPaused, .playerChapters, .buffering, .playbackFailure,
                .unknownDuration, .directorySearch, .searchNoResults, .directoryFailure, .rssFailure,
                .alreadyFollowing, .missingArtwork, .syncStress:
            break
        }
    }

    @MainActor
    static func playbackEngine(for _: Scenario) -> ManualPlaybackEngine {
        ManualPlaybackEngine(automaticallyPrepare: false)
    }

    @MainActor
    static func configure(_ engine: ManualPlaybackEngine, for scenario: Scenario, controller: PlaybackController) {
        switch scenario {
        case .populated, .playerPaused, .playerChapters, .offlineDownloaded, .syncMerge:
            engine.emitPrepared(
                duration: scenario == .playerChapters
                    && ProcessInfo.processInfo.arguments.contains("--podknot-long-chapter-times")
                    ? longChapterDuration : 1979
            )
            let defaultPosition = scenario == .playerPaused || scenario == .playerChapters ||
                scenario == .offlineDownloaded || scenario == .syncMerge
                ? 768.0 : 0
            engine.emitTime(engine.currentPosition() ?? defaultPosition)
            engine.emitTransport(isPlaying: false)
        case .buffering:
            engine.emitPrepared(duration: 1979)
            controller.resumePlayback()
            engine.emitBuffering()
        case .playbackFailure:
            engine.emitPrepared(duration: 1979)
            engine.emitFailure()
        case .unknownDuration:
            engine.emitPrepared()
            engine.emitTransport(isPlaying: false)
        case .missingArtwork:
            engine.emitPrepared(duration: 1200)
            engine.emitTransport(isPlaying: false)
        case .emptyLibrary, .directorySearch, .searchNoResults, .directoryFailure, .rssFailure, .alreadyFollowing,
                .downloadFailure, .storageFull, .offlineUnavailable, .syncStress:
            break
        }
        if let rawPosition = ProcessInfo.processInfo.environment["PODKNOT_UI_BACKGROUND_POSITION"],
           let position = TimeInterval(rawPosition) {
            engine.setCurrentPositionForTesting(position)
        }
    }

    static func directoryClient(for scenario: Scenario) -> PodcastDirectoryClient {
        PodcastDirectoryClient(session: session(for: scenario))
    }

    static func rssClient(for scenario: Scenario) -> RSSClient {
        RSSClient(session: session(for: scenario))
    }

    static func downloadSessionConfiguration(for scenario: Scenario) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["X-PodKnot-Fixture": scenario.rawValue]
        configuration.protocolClasses = [FixtureURLProtocol.self]
        return configuration
    }

    private static func session(for scenario: Scenario) -> URLSession {
        URLSession(configuration: downloadSessionConfiguration(for: scenario))
    }

    @concurrent
    static func makeStressPodcasts() async -> [Podcast] {
        let chapters = (0 ..< 5).map { index in
            Chapter(title: "Stress Chapter \(index + 1)", startTime: TimeInterval(index * 300))
        }

        return (1 ... 20).map { feedNumber in
            let feedID = String(format: "%02d", feedNumber)
            let feedURL = URL(string: "https://fixtures.podknot.example/stress-\(feedID).xml")!
            let episodes = (1 ... 500).map { episodeNumber in
                let guid = String(format: "stress-%02d-%03d", feedNumber, episodeNumber)
                return Episode(
                    guid: guid,
                    title: String(format: "Stress Episode %02d-%03d", feedNumber, episodeNumber),
                    enclosureURL: URL(string: "https://fixtures.podknot.example/\(guid).mp3")!,
                    publicationDate: Date(
                        timeIntervalSince1970: TimeInterval(1_800_000_000 + feedNumber * 500 + episodeNumber)
                    ),
                    duration: 1800,
                    chapters: chapters
                )
            }
            return Podcast(
                requestedURL: feedURL,
                effectiveURL: feedURL,
                title: "Stress Feed \(feedID)",
                author: "PodKnot",
                description: "A stable sync performance fixture.",
                episodes: episodes
            )
        }
    }

    private static let atlasDirectory = DirectoryPodcast(
        title: "Atlas Signals",
        author: "PodKnot",
        feedURL: URL(string: "https://fixtures.podknot.example/atlas.xml")!
    )

    private struct AtlasEpisodeFixture {
        let title: String
        let date: TimeInterval
        let duration: TimeInterval
    }

    private static let atlasEpisodeData = [
        AtlasEpisodeFixture(title: "First Coordinates", date: 1_704_499_200, duration: 1979),
        AtlasEpisodeFixture(title: "Second Bearings", date: 1_704_412_800, duration: 1400),
        AtlasEpisodeFixture(title: "Third Horizon", date: 1_704_326_400, duration: 900),
        AtlasEpisodeFixture(title: "Fourth Meridian", date: 1_704_240_000, duration: 1200),
        AtlasEpisodeFixture(title: "Fifth Beacon", date: 1_704_153_600, duration: 1200),
        AtlasEpisodeFixture(title: "Sixth Signal", date: 1_704_067_200, duration: 1200)
    ]

    private static let atlasFirstEpisodeDescription = #"""
        <p>A <strong>first dispatch</strong> from the <em>edge of the map</em>.</p>
        <p>This dispatch maps the trail beyond the familiar landmarks and unfamiliar terrain, tracing every faint signal until the next expedition finally comes into view.</p>
        <p>It records the weather, terrain, and signals found along the route.</p>
        <p>The final coordinates point toward the next expedition.</p>
        <p>Read the <a href="https://fixtures.podknot.example/atlas-001">Atlas field notes</a>.</p>
        """#

    private static func atlasEpisode(
        number: Int,
        data: AtlasEpisodeFixture,
        scenario: Scenario
    ) -> Episode {
        Episode(
            guid: String(format: "atlas-%03d", number),
            title: number == 1 && ProcessInfo.processInfo.arguments.contains("--podknot-player-long-title")
                ? "First Coordinates — an intentionally long fixture title that verifies the bottom player "
                    + "remains usable when episode metadata exceeds the accessory's available width"
                : data.title,
            description: number == 1
                ? (ProcessInfo.processInfo.arguments.contains("--podknot-episode-wrapped-entities")
                    ? #"<p>Stories about our lives&amp;nbsp;and yours. Read the <a href="https://fixtures.podknot.example/atlas-001">field notes</a>.</p>"#
                    : atlasFirstEpisodeDescription)
                : nil,
            enclosureURL: URL(string: "https://fixtures.podknot.example/atlas-\(String(format: "%03d", number)).mp3")!,
            publicationDate: hasManyEpisodesFixture
                || ProcessInfo.processInfo.arguments.contains("--podknot-library-date-order")
                ? Date(timeIntervalSince1970: data.date) : nil,
            duration: number == 1 && scenario == .unknownDuration ? nil :
                number == 1 && scenario == .playerChapters
                    && ProcessInfo.processInfo.arguments.contains("--podknot-long-chapter-times")
                    ? longChapterDuration : data.duration,
            chapters: number == 1 && scenario == .playerChapters ? playerChapters : []
        )
    }

    private static func atlas(for scenario: Scenario) -> Podcast {
        let episodeCount = hasManyEpisodesFixture ? atlasEpisodeData.count :
            (scenario == .syncMerge ? 4 : 3)
        var episodes = atlasEpisodeData.prefix(episodeCount).enumerated().map {
            atlasEpisode(number: $0.offset + 1, data: $0.element, scenario: scenario)
        }
        if let badgeCount = Int(ProcessInfo.processInfo.environment["PODKNOT_BADGE_EPISODES"] ?? ""),
           badgeCount > episodes.count {
            episodes += ((episodes.count + 1) ... badgeCount).map { number in
                Episode(
                    guid: String(format: "atlas-%03d", number),
                    title: "Episode \(number)",
                    enclosureURL: URL(string: "https://fixtures.podknot.example/atlas-\(number).mp3")!,
                    duration: 1200
                )
            }
        }
        episodes += dockScrollEpisodes(for: scenario)

        return Podcast(
            requestedURL: atlasDirectory.feedURL,
            effectiveURL: atlasDirectory.feedURL,
            title: ProcessInfo.processInfo.arguments.contains("--podknot-detail-long-titles")
                ? "Field Atlas: Stories of Nature, Science, and the Places We Call Home"
                : atlasDirectory.title,
            author: atlasDirectory.author,
            description: ProcessInfo.processInfo.arguments.contains("--podknot-detail-long-description")
                ? "Stories about the places we live, and the people and ideas shaping them.\n\n\n"
                    + "Each journey follows a different trail through the cities, landscapes, "
                    + "memories, and communities we call home, with stories that extend well "
                    + "beyond a short preview."
                : ProcessInfo.processInfo.arguments.contains("--podknot-detail-escaped-description")
                    ? "Stories about our lives&nbsp;and yours."
                    : "Dispatches from the edge of the map.",
            artworkURL: atlasDirectory.artworkURL,
            websiteURL: URL(string: "https://fixtures.podknot.example/atlas"),
            categories: [
                PodcastCategory(name: "Technology"),
                PodcastCategory(name: "Design", parent: "Arts")
            ],
            copyright: "Copyright © 2026 PodKnot",
            episodes: episodes
        )
    }

    private static func dockScrollEpisodes(for scenario: Scenario) -> [Episode] {
        guard scenario == .populated,
              ProcessInfo.processInfo.arguments.contains("--podknot-dock-scroll-fixture")
                || ProcessInfo.processInfo.arguments.contains("--podknot-scroll-queue")
        else {
            return []
        }

        let firstEpisodeNumber = hasManyEpisodesFixture ? atlasEpisodeData.count + 1 : 4
        return (firstEpisodeNumber ..< firstEpisodeNumber + 12).map {
            let identifier = String(format: "atlas-%03d", $0)
            return Episode(
                guid: identifier,
                title: "Fixture Episode \($0)",
                enclosureURL: URL(string: "https://fixtures.podknot.example/\(identifier).mp3")!,
                duration: 1200
            )
        }
    }

    /// A big gPodder sync's shape: many finished episodes, all dated to the same day.
    @MainActor
    private static func seedHistoryStress(into store: LibraryStore) async throws {
        let count = Int(ProcessInfo.processInfo.environment["PODKNOT_HISTORY_STRESS_COUNT"] ?? "") ?? 1500
        let url = URL(string: "https://fixtures.podknot.example/history-stress.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Synced Archive", author: "PodKnot",
            description: "Many finished episodes from one sync.",
            episodes: (1 ... count).map {
                Episode(
                    guid: String(format: "synced-%04d", $0),
                    title: "Synced Episode \($0)",
                    enclosureURL: URL(string: "https://fixtures.podknot.example/synced-\($0).mp3")!,
                    duration: 1800
                )
            }
        )
        guard case .followed(let feedID) = try await store.follow(podcast) else { return }
        try await store.fixtureFinishAllEpisodes(of: feedID, at: Date())
    }

    private static let localOnlyPodcast = Podcast(
        requestedURL: URL(string: "https://fixtures.podknot.example/local-only.xml")!,
        effectiveURL: URL(string: "https://fixtures.podknot.example/local-only.xml")!,
        title: "Local Only Dispatches",
        author: "PodKnot",
        description: "A local-only fixture podcast.",
        episodes: [
            Episode(
                guid: "local-only-001",
                title: "Local Only Dispatch",
                enclosureURL: URL(string: "https://fixtures.podknot.example/local-only-001.mp3")!,
                publicationDate: ProcessInfo.processInfo.arguments.contains("--podknot-library-date-order")
                    ? Date(timeIntervalSince1970: atlasEpisodeData[0].date - 172_800) : nil,
                duration: 1200
            )
        ]
    )

    private static let missingArtworkPodcast = Podcast(
        requestedURL: URL(string: "https://fixtures.podknot.example/no-art.xml")!,
        effectiveURL: URL(string: "https://fixtures.podknot.example/no-art.xml")!,
        title: "No Cover Stories",
        author: "PodKnot",
        description: "A podcast without cover art.",
        episodes: [
            Episode(
                guid: "no-art-001",
                title: "Uncovered",
                enclosureURL: URL(string: "https://fixtures.podknot.example/no-art-001.mp3")!,
                duration: 1200
            )
        ]
    )
}

private final class FixtureSaveDelayControl: @unchecked Sendable {
    private let lock = NSLock()
    private var isArmed = false
    private var hasDelayed = false

    func reset() {
        lock.withLock {
            isArmed = false
            hasDelayed = false
        }
    }

    func armAfterSeeding() {
        lock.withLock {
            isArmed = true
        }
    }

    func delayFirstPostSeedSave() {
        let shouldDelay = lock.withLock {
            guard isArmed, !hasDelayed else { return false }
            hasDelayed = true
            return true
        }
        if shouldDelay {
            Thread.sleep(forTimeInterval: 2)
        }
    }
}

private final class FixtureURLProtocol: URLProtocol {
    private struct FixtureResponse {
        let status: Int
        let contentType: String
        let body: String
        var effectiveURL: URL? = nil
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard request.value(forHTTPHeaderField: "X-PodKnot-Fixture") != nil else {
            return false
        }
        return request.url?.host == "itunes.apple.com" || request.url?.host == "fixtures.podknot.example"
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let client,
              let url = request.url,
              let fixture = response(for: url),
              let response = HTTPURLResponse(
                  url: fixture.effectiveURL ?? url,
                  statusCode: fixture.status,
                  httpVersion: nil,
                  headerFields: ["Content-Type": fixture.contentType]
              )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data(fixture.body.utf8))
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func response(for url: URL) -> FixtureResponse? {
        guard let scenario = request.value(forHTTPHeaderField: "X-PodKnot-Fixture")
            .flatMap(UITestFixtureCatalog.Scenario.init(rawValue:))
        else {
            return nil
        }
        // Discover's chart and lookup requests have no fixtures; they fail so the screen keeps its idle state.
        if url.host == "itunes.apple.com", url.path != "/search" {
            return FixtureResponse(status: 404, contentType: "text/plain", body: "")
        }
        switch (url.host, scenario) {
        case ("itunes.apple.com", .directorySearch), ("itunes.apple.com", .alreadyFollowing):
            return FixtureResponse(
                status: 200,
                contentType: "application/json",
                body: "{\"results\":[{\"collectionName\":\"Atlas Signals\",\"artistName\":\"PodKnot\","
                    + "\"genres\":[\"Technology\",\"Arts\",\"Podcasts\"],"
                    + "\"feedUrl\":\"https://fixtures.podknot.example/atlas.xml\"}]}"
            )
        case ("itunes.apple.com", .populated):
            let atlas = "{\"collectionName\":\"Atlas Signals\",\"artistName\":\"PodKnot\","
                + "\"releaseDate\":\"2026-07-01T06:00:00Z\","
                + "\"feedUrl\":\"https://fixtures.podknot.example/atlas.xml\"}"
            guard ProcessInfo.processInfo.arguments.contains("--podknot-studio-matches") else {
                return FixtureResponse(status: 200, contentType: "application/json", body: "{\"results\":[\(atlas)]}")
            }
            let others = [
                ("Tomorrow’s Materials", "tomorrow", "2026-09-20T06:00:00Z"),
                ("Night Shift", "night", "2026-09-10T06:00:00Z"),
                ("The Long Route", "route", "2026-08-01T06:00:00Z")
            ].map { title, path, date in
                "{\"collectionName\":\"\(title)\",\"artistName\":\"PodKnot\","
                    + "\"releaseDate\":\"\(date)\","
                    + "\"feedUrl\":\"https://fixtures.podknot.example/\(path).xml\"}"
            }
            let more = ProcessInfo.processInfo.arguments.contains("--podknot-studio-many")
                ? (1 ... 4).map { number in
                    "{\"collectionName\":\"Field Report \(number)\",\"artistName\":\"PodKnot\","
                        + "\"releaseDate\":\"2025-01-0\(number)T06:00:00Z\","
                        + "\"feedUrl\":\"https://fixtures.podknot.example/report-\(number).xml\"}"
                } : []
            let duplicate = "{\"collectionName\":\"Atlas Signals\",\"artistName\":\"PodKnot\","
                + "\"releaseDate\":\"2025-01-01T06:00:00Z\","
                + "\"feedUrl\":\"https://fixtures.podknot.example/atlas.xml\"}"
            let unrelated = "{\"collectionName\":\"Other Studio\",\"artistName\":\"Other\","
                + "\"feedUrl\":\"https://fixtures.podknot.example/other.xml\"}"
            return FixtureResponse(
                status: 200,
                contentType: "application/json",
                body: "{\"results\":[\(([atlas] + others + more + [duplicate, unrelated]).joined(separator: ","))]}"
            )
        case ("itunes.apple.com", .searchNoResults):
            return FixtureResponse(
                status: 200,
                contentType: "application/json",
                body: #"{"results":[]}"#
            )
        case ("itunes.apple.com", .directoryFailure), ("fixtures.podknot.example", .rssFailure):
            return FixtureResponse(status: 503, contentType: "text/plain", body: "")
        case ("fixtures.podknot.example", .populated)
            where ["/tomorrow.xml", "/night.xml", "/route.xml"].contains(url.path):
            let title: String
            switch url.path {
            case "/tomorrow.xml": title = "Tomorrow’s Materials"
            case "/night.xml": title = "Night Shift"
            default: title = "The Long Route"
            }
            return FixtureResponse(
                status: 200,
                contentType: "application/rss+xml",
                body: "<rss version=\"2.0\"><channel><title>\(title)</title>"
                    + "<itunes:author xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\">PodKnot</itunes:author>"
                    + "<description>Studio podcast preview.</description>"
                    + "<item><guid>\(url.lastPathComponent)-001</guid><title>First episode</title>"
                    + "<enclosure url=\"https://fixtures.podknot.example/studio.mp3\"/></item></channel></rss>"
            )
        case ("fixtures.podknot.example", .directorySearch),
             ("fixtures.podknot.example", .alreadyFollowing):
            return FixtureResponse(
                status: 200,
                contentType: "application/rss+xml",
                body: "<rss version=\"2.0\"><channel><title>Atlas Signals</title>"
                    + "<link>https://fixtures.podknot.example/atlas</link>"
                    + "<author>PodKnot</author><description>Dispatches from the edge of the map.</description>"
                    + "<item><guid>atlas-001</guid><title>First Coordinates</title>"
                    + "<description>Episode notes about finding our bearings.</description>"
                    + "<enclosure url=\"https://fixtures.podknot.example/atlas-001.mp3\"/></item></channel></rss>",
                effectiveURL: url.path == "/atlas-alias.xml"
                    ? URL(string: "https://fixtures.podknot.example/atlas.xml") : nil
            )
        case ("fixtures.podknot.example", .downloadFailure)
            where url.pathExtension == "mp3":
            return FixtureResponse(status: 200, contentType: "audio/mpeg", body: "fixture audio")
        case ("fixtures.podknot.example", .storageFull)
            where url.pathExtension == "mp3":
            return FixtureResponse(status: 200, contentType: "audio/mpeg", body: "fixture audio")
        default:
            return nil
        }
    }
}
#endif
