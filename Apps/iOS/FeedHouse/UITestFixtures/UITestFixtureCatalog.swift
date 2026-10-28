#if DEBUG
import Foundation
import FeedHouseCore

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
        case syncStress
    }

    static var currentScenario: Scenario? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["FEEDHOUSE_UI_TESTING"] == "1" else {
            return nil
        }
        return Scenario(rawValue: environment["FEEDHOUSE_SCENARIO"] ?? "")
    }

    static var resetsState: Bool {
        ProcessInfo.processInfo.environment["FEEDHOUSE_RESET_STATE"] == "1"
    }

    private static var hasManyEpisodesFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--feedhouse-many-episodes")
    }
    private static let saveDelayControl = FixtureSaveDelayControl()

    private static var delaysLibrarySave: Bool {
        ProcessInfo.processInfo.arguments.contains("--feedhouse-delay-library-save")
    }
    private static var hasSyncStressFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--feedhouse-sync-stress")
    }
    private static func makeLibrarySaveHook() -> (@Sendable () throws -> Void)? {
        guard delaysLibrarySave else { return nil }
        let control = saveDelayControl
        return { control.delayFirstPostSeedSave() }
    }

    static var usesConnectedGPodderFixture: Bool {
        ProcessInfo.processInfo.arguments.contains("--feedhouse-gpodder-connected")
    }

    private static var requestServerURL: URL? {
        ProcessInfo.processInfo.environment["FEEDHOUSE_GPO_SERVER_URL"].flatMap(URL.init(string:))
    }

    @MainActor
    static func makeGPodderSyncService(
        for scenario: Scenario,
        libraryStore: LibraryStore,
        playbackController: PlaybackController
    ) throws -> GPodderSyncService {
        let defaultsSuiteName = "xyz.kuvshynov.FeedHouse.UITests.\(scenario.rawValue).gpodder"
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

        defaults?.set("feedhouse-ui-test-device", forKey: "gpodder.deviceID")
        // The Keychain-first device ID read must see this value, never one left by an earlier run.
        try secrets.set("feedhouse-ui-test-device", for: "device.id")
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
                deviceID: "feedhouse-ui-test-device"
            ),
            lastSuccessfulSync: Date(timeIntervalSince1970: 1_789_992_000),
            libraryStore: libraryStore,
            playbackController: playbackController,
            stateStore: stateStore
        )
    }

    /// A cloud model client whose secrets live in a fixture suite, since UI test builds have no Keychain access.
    static func makeCloudModelClient() -> CloudModelClient {
        let secrets = FixtureGPodderSecrets(suiteName: "xyz.kuvshynov.FeedHouse.UITests.cloudModel.secrets")
        if resetsState { secrets.reset() }
        return CloudModelClient(secrets: secrets)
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

        func set(_ value: String, for key: String, thisDeviceOnly _: Bool) throws {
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
        if ProcessInfo.processInfo.arguments.contains("--feedhouse-many-chapters") {
            return (0 ..< 24).map { index in
                Chapter(
                    title: "Field notes \(index + 1): mapping the latest signals and landmarks",
                    startTime: TimeInterval(index * 80)
                )
            }
        }
        let longTimes = ProcessInfo.processInfo.arguments.contains("--feedhouse-long-chapter-times")
        let closingTitle = ProcessInfo.processInfo.arguments.contains("--feedhouse-long-chapter-title")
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
                NotificationPreferences.enabledPodcastsKey, PlaybackPreferences.keepInterruptedEpisodeKey,
                PlaybackPreferences.keepInterruptedPodcastsKey, PlaybackPreferences.replaceInterruptedPodcastsKey
            ] + CloudModelPreferences.keys {
                UserDefaults.standard.removeObject(forKey: key)
            }
            if ProcessInfo.processInfo.arguments.contains("--feedhouse-minutes-duration") {
                UserDefaults.standard.set(
                    DurationDisplayStyle.minutes.rawValue,
                    forKey: DurationDisplayStyle.storageKey
                )
            } else if ProcessInfo.processInfo.arguments.contains("--feedhouse-hours-duration") {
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

    static func mediaCacheDirectory(for scenario: Scenario) throws -> URL {
        try fixtureDirectory(for: scenario).appendingPathComponent("MediaCache", isDirectory: true)
    }

    /// Saved transcripts stay with the scenario so a reset clears them; speech models are shared across scenarios.
    static func transcriptsDirectory(for scenario: Scenario) throws -> URL {
        try fixtureDirectory(for: scenario).appendingPathComponent("Transcripts", isDirectory: true)
    }

    static func fixtureDirectory(for scenario: Scenario) throws -> URL {
        let directory = URL.applicationSupportDirectory
            .appendingPathComponent("FeedHouseUITests", isDirectory: true)
            .appendingPathComponent(scenario.rawValue, isDirectory: true)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @MainActor
    static func seed(_ scenario: Scenario, into store: LibraryStore) async throws {
        if ProcessInfo.processInfo.arguments.contains("--feedhouse-history-stress") {
            try await seedHistoryStress(into: store)
        }
        switch scenario {
        case .populated, .playerPaused, .playerChapters, .buffering, .playbackFailure, .unknownDuration,
                .alreadyFollowing, .downloadFailure, .storageFull, .offlineDownloaded, .offlineUnavailable:
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--feedhouse-library-date-order") {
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
            if scenario == .populated, ProcessInfo.processInfo.arguments.contains("--feedhouse-topic-transcript") {
                try TranscriptStore(directory: transcriptsDirectory(for: scenario)).save(topicTranscript, for: current)
            }
            if scenario == .populated || scenario == .playerPaused || scenario == .playerChapters ||
                scenario == .buffering || scenario == .playbackFailure || scenario == .unknownDuration ||
                scenario == .offlineDownloaded {
                // Near-end means the media actually finished; the queue only advances after a real end.
                let nearEnd = scenario == .populated
                    && ProcessInfo.processInfo.arguments.contains("--feedhouse-near-end")
                try await seedPlayback(
                    current,
                    position: nearEnd
                        ? 1978.5
                        : scenario == .playerPaused || scenario == .playerChapters ||
                            scenario == .offlineDownloaded
                            ? 768 : 0,
                    reason: nearEnd ? .ended : .pause,
                    in: store
                )
            }
            if scenario == .populated || scenario == .offlineDownloaded {
                let queue = ProcessInfo.processInfo.arguments.contains("--feedhouse-scroll-queue")
                    ? (2 ... 9).map {
                        EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", $0))
                    }
                    : [
                        EpisodeID(feedID: feedID, guid: "atlas-002"),
                        EpisodeID(feedID: feedID, guid: "atlas-003")
                    ]
                try await store.setQueue(queue)
            }
            if hasManyEpisodesFixture {
                try await store.setPlayed(EpisodeID(feedID: feedID, guid: "atlas-003"), isPlayed: true)
            }
            if ProcessInfo.processInfo.arguments.contains("--feedhouse-home-releases"),
               !hasManyEpisodesFixture {
                let oldestNumber = Int(ProcessInfo.processInfo.environment["FEEDHOUSE_BADGE_EPISODES"] ?? "") ?? 3
                try await store.setPlayed(
                    EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", oldestNumber)),
                    isPlayed: true
                )
            }
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--feedhouse-home-recent-listening") {
                for number in [1, 2, 4, 5] {
                    try await seedPlayback(
                        EpisodeID(feedID: feedID, guid: String(format: "atlas-%03d", number)),
                        position: TimeInterval(number * 60),
                        in: store
                    )
                }
            }
            if scenario == .populated,
               ProcessInfo.processInfo.arguments.contains("--feedhouse-catch-up-queue") {
                try await store.setQueue([
                    EpisodeID(feedID: feedID, guid: "atlas-003"),
                    EpisodeID(feedID: feedID, guid: "atlas-002")
                ])
            }
            if hasManyEpisodesFixture,
               ProcessInfo.processInfo.arguments.contains("--feedhouse-catch-up-older-listened") {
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
            queue: store.session.queue,
            rate: store.session.rate,
            sleepDeadline: store.session.sleepDeadline,
            sleepEndEpisode: store.session.sleepEndEpisode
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
        guard let episode = store.allEpisodes.first(where: { $0.id.guid == "atlas-001" }) else {
            return
        }

        switch scenario {
        case .downloadFailure:
            try await downloads.applyFixture(.failed(.transport(message: "Offline")), to: episode)
        case .storageFull:
            try await downloads.applyFixture(.failed(.storageFull), to: episode)
        case .offlineDownloaded:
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
    static func playbackEngine() -> ManualPlaybackEngine {
        ManualPlaybackEngine(automaticallyPrepare: false)
    }

    @MainActor
    static func configure(_ engine: ManualPlaybackEngine, for scenario: Scenario, controller: PlaybackController) {
        switch scenario {
        case .populated, .playerPaused, .playerChapters, .offlineDownloaded:
            engine.emitPrepared(
                duration: scenario == .playerChapters
                    && ProcessInfo.processInfo.arguments.contains("--feedhouse-long-chapter-times")
                    ? longChapterDuration : 1979
            )
            let defaultPosition = scenario == .playerPaused || scenario == .playerChapters ||
                scenario == .offlineDownloaded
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
        if let rawPosition = ProcessInfo.processInfo.environment["FEEDHOUSE_UI_BACKGROUND_POSITION"],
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
        configuration.httpAdditionalHeaders = ["X-FeedHouse-Fixture": scenario.rawValue]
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
            let feedURL = URL(string: "https://fixtures.feedhouse.example/stress-\(feedID).xml")!
            let episodes = (1 ... 500).map { episodeNumber in
                let guid = String(format: "stress-%02d-%03d", feedNumber, episodeNumber)
                return Episode(
                    guid: guid,
                    title: String(format: "Stress Episode %02d-%03d", feedNumber, episodeNumber),
                    enclosureURL: URL(string: "https://fixtures.feedhouse.example/\(guid).mp3")!,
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
                author: "FeedHouse",
                description: "A stable sync performance fixture.",
                episodes: episodes
            )
        }
    }

    private static let atlasDirectory = DirectoryPodcast(
        title: "Atlas Signals",
        author: "FeedHouse",
        feedURL: URL(string: "https://fixtures.feedhouse.example/atlas.xml")!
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
        <p>Read the <a href="https://fixtures.feedhouse.example/atlas-001">Atlas field notes</a>.</p>
        """#

    private static func atlasEpisode(
        number: Int,
        data: AtlasEpisodeFixture,
        scenario: Scenario
    ) -> Episode {
        Episode(
            guid: String(format: "atlas-%03d", number),
            title: number == 1 && ProcessInfo.processInfo.arguments.contains("--feedhouse-player-long-title")
                ? "First Coordinates — an intentionally long fixture title that verifies the bottom player "
                    + "remains usable when episode metadata exceeds the accessory's available width"
                : data.title,
            description: number == 1
                ? (ProcessInfo.processInfo.arguments.contains("--feedhouse-episode-wrapped-entities")
                    ? #"<p>Stories about our lives&amp;nbsp;and yours. Read the <a href="https://fixtures.feedhouse.example/atlas-001">field notes</a>.</p>"#
                    : atlasFirstEpisodeDescription)
                : nil,
            enclosureURL: URL(string: "https://fixtures.feedhouse.example/atlas-\(String(format: "%03d", number)).mp3")!,
            publicationDate: hasManyEpisodesFixture
                || ProcessInfo.processInfo.arguments.contains("--feedhouse-library-date-order")
                ? Date(timeIntervalSince1970: data.date) : nil,
            duration: number == 1 && scenario == .unknownDuration ? nil :
                number == 1 && scenario == .playerChapters
                    && ProcessInfo.processInfo.arguments.contains("--feedhouse-long-chapter-times")
                    ? longChapterDuration : data.duration,
            chapters: number == 1 && scenario == .playerChapters ? playerChapters : []
        )
    }

    private static func atlas(for scenario: Scenario) -> Podcast {
        let episodeCount = hasManyEpisodesFixture ? atlasEpisodeData.count : 3
        var episodes = atlasEpisodeData.prefix(episodeCount).enumerated().map {
            atlasEpisode(number: $0.offset + 1, data: $0.element, scenario: scenario)
        }
        if let badgeCount = Int(ProcessInfo.processInfo.environment["FEEDHOUSE_BADGE_EPISODES"] ?? ""),
           badgeCount > episodes.count {
            episodes += ((episodes.count + 1) ... badgeCount).map { number in
                Episode(
                    guid: String(format: "atlas-%03d", number),
                    title: "Episode \(number)",
                    enclosureURL: URL(string: "https://fixtures.feedhouse.example/atlas-\(number).mp3")!,
                    duration: 1200
                )
            }
        }
        episodes += dockScrollEpisodes(for: scenario)

        return Podcast(
            requestedURL: atlasDirectory.feedURL,
            effectiveURL: atlasDirectory.feedURL,
            title: ProcessInfo.processInfo.arguments.contains("--feedhouse-detail-long-titles")
                ? "Field Atlas: Stories of Nature, Science, and the Places We Call Home"
                : atlasDirectory.title,
            author: atlasDirectory.author,
            description: ProcessInfo.processInfo.arguments.contains("--feedhouse-detail-long-description")
                ? "Stories about the places we live, and the people and ideas shaping them.\n\n\n"
                    + "Each journey follows a different trail through the cities, landscapes, "
                    + "memories, and communities we call home, with stories that extend well "
                    + "beyond a short preview."
                : ProcessInfo.processInfo.arguments.contains("--feedhouse-detail-escaped-description")
                    ? "Stories about our lives&nbsp;and yours."
                    : "Dispatches from the edge of the map.",
            artworkURL: atlasDirectory.artworkURL,
            websiteURL: URL(string: "https://fixtures.feedhouse.example/atlas"),
            categories: [
                PodcastCategory(name: "Technology"),
                PodcastCategory(name: "Design", parent: "Arts")
            ],
            copyright: "Copyright © 2026 FeedHouse",
            episodes: episodes
        )
    }

    private static func dockScrollEpisodes(for scenario: Scenario) -> [Episode] {
        guard scenario == .populated,
              ProcessInfo.processInfo.arguments.contains("--feedhouse-dock-scroll-fixture")
                || ProcessInfo.processInfo.arguments.contains("--feedhouse-scroll-queue")
        else {
            return []
        }

        let firstEpisodeNumber = hasManyEpisodesFixture ? atlasEpisodeData.count + 1 : 4
        return (firstEpisodeNumber ..< firstEpisodeNumber + 12).map {
            let identifier = String(format: "atlas-%03d", $0)
            return Episode(
                guid: identifier,
                title: "Fixture Episode \($0)",
                enclosureURL: URL(string: "https://fixtures.feedhouse.example/\(identifier).mp3")!,
                duration: 1200
            )
        }
    }

    /// A big gPodder sync's shape: many finished episodes, all dated to the same day.
    @MainActor
    private static func seedHistoryStress(into store: LibraryStore) async throws {
        let count = Int(ProcessInfo.processInfo.environment["FEEDHOUSE_HISTORY_STRESS_COUNT"] ?? "") ?? 1500
        let url = URL(string: "https://fixtures.feedhouse.example/history-stress.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Synced Archive", author: "FeedHouse",
            description: "Many finished episodes from one sync.",
            episodes: (1 ... count).map {
                Episode(
                    guid: String(format: "synced-%04d", $0),
                    title: "Synced Episode \($0)",
                    enclosureURL: URL(string: "https://fixtures.feedhouse.example/synced-\($0).mp3")!,
                    duration: 1800
                )
            }
        )
        guard case .followed(let feedID) = try await store.follow(podcast) else { return }
        try await store.fixtureFinishAllEpisodes(of: feedID, at: Date())
    }

    private static let localOnlyPodcast = Podcast(
        requestedURL: URL(string: "https://fixtures.feedhouse.example/local-only.xml")!,
        effectiveURL: URL(string: "https://fixtures.feedhouse.example/local-only.xml")!,
        title: "Local Only Dispatches",
        author: "FeedHouse",
        description: "A local-only fixture podcast.",
        episodes: [
            Episode(
                guid: "local-only-001",
                title: "Local Only Dispatch",
                enclosureURL: URL(string: "https://fixtures.feedhouse.example/local-only-001.mp3")!,
                publicationDate: ProcessInfo.processInfo.arguments.contains("--feedhouse-library-date-order")
                    ? Date(timeIntervalSince1970: atlasEpisodeData[0].date - 172_800) : nil,
                duration: 1200
            )
        ]
    )

    private static let missingArtworkPodcast = Podcast(
        requestedURL: URL(string: "https://fixtures.feedhouse.example/no-art.xml")!,
        effectiveURL: URL(string: "https://fixtures.feedhouse.example/no-art.xml")!,
        title: "No Cover Stories",
        author: "FeedHouse",
        description: "A podcast without cover art.",
        episodes: [
            Episode(
                guid: "no-art-001",
                title: "Uncovered",
                enclosureURL: URL(string: "https://fixtures.feedhouse.example/no-art-001.mp3")!,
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
        guard request.value(forHTTPHeaderField: "X-FeedHouse-Fixture") != nil else {
            return false
        }
        return request.url?.host == "itunes.apple.com" || request.url?.host == "fixtures.feedhouse.example"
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
        guard let scenario = request.value(forHTTPHeaderField: "X-FeedHouse-Fixture")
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
                body: "{\"results\":[{\"collectionName\":\"Atlas Signals\",\"artistName\":\"FeedHouse\","
                    + "\"genres\":[\"Technology\",\"Arts\",\"Podcasts\"],"
                    + "\"feedUrl\":\"https://fixtures.feedhouse.example/atlas.xml\"}]}"
            )
        case ("itunes.apple.com", .populated):
            let atlas = "{\"collectionName\":\"Atlas Signals\",\"artistName\":\"FeedHouse\","
                + "\"releaseDate\":\"2026-07-01T06:00:00Z\","
                + "\"feedUrl\":\"https://fixtures.feedhouse.example/atlas.xml\"}"
            guard ProcessInfo.processInfo.arguments.contains("--feedhouse-studio-matches") else {
                return FixtureResponse(status: 200, contentType: "application/json", body: "{\"results\":[\(atlas)]}")
            }
            let others = [
                ("Tomorrow’s Materials", "tomorrow", "2026-09-20T06:00:00Z"),
                ("Night Shift", "night", "2026-09-10T06:00:00Z"),
                ("The Long Route", "route", "2026-08-01T06:00:00Z")
            ].map { title, path, date in
                "{\"collectionName\":\"\(title)\",\"artistName\":\"FeedHouse\","
                    + "\"releaseDate\":\"\(date)\","
                    + "\"feedUrl\":\"https://fixtures.feedhouse.example/\(path).xml\"}"
            }
            let more = ProcessInfo.processInfo.arguments.contains("--feedhouse-studio-many")
                ? (1 ... 4).map { number in
                    "{\"collectionName\":\"Field Report \(number)\",\"artistName\":\"FeedHouse\","
                        + "\"releaseDate\":\"2025-01-0\(number)T06:00:00Z\","
                        + "\"feedUrl\":\"https://fixtures.feedhouse.example/report-\(number).xml\"}"
                } : []
            let duplicate = "{\"collectionName\":\"Atlas Signals\",\"artistName\":\"FeedHouse\","
                + "\"releaseDate\":\"2025-01-01T06:00:00Z\","
                + "\"feedUrl\":\"https://fixtures.feedhouse.example/atlas.xml\"}"
            let unrelated = "{\"collectionName\":\"Other Studio\",\"artistName\":\"Other\","
                + "\"feedUrl\":\"https://fixtures.feedhouse.example/other.xml\"}"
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
        case ("itunes.apple.com", .directoryFailure), ("fixtures.feedhouse.example", .rssFailure):
            return FixtureResponse(status: 503, contentType: "text/plain", body: "")
        case ("fixtures.feedhouse.example", .populated)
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
                    + "<itunes:author xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\">FeedHouse</itunes:author>"
                    + "<description>Studio podcast preview.</description>"
                    + "<item><guid>\(url.lastPathComponent)-001</guid><title>First episode</title>"
                    + "<enclosure url=\"https://fixtures.feedhouse.example/studio.mp3\"/></item></channel></rss>"
            )
        case ("fixtures.feedhouse.example", .directorySearch),
             ("fixtures.feedhouse.example", .alreadyFollowing):
            return FixtureResponse(
                status: 200,
                contentType: "application/rss+xml",
                body: "<rss version=\"2.0\"><channel><title>Atlas Signals</title>"
                    + "<link>https://fixtures.feedhouse.example/atlas</link>"
                    + "<author>FeedHouse</author><description>Dispatches from the edge of the map.</description>"
                    + "<item><guid>atlas-001</guid><title>First Coordinates</title>"
                    + "<description>Episode notes about finding our bearings.</description>"
                    + "<enclosure url=\"https://fixtures.feedhouse.example/atlas-001.mp3\"/></item></channel></rss>",
                effectiveURL: url.path == "/atlas-alias.xml"
                    ? URL(string: "https://fixtures.feedhouse.example/atlas.xml") : nil
            )
        case ("fixtures.feedhouse.example", .downloadFailure)
            where url.pathExtension == "mp3":
            return FixtureResponse(status: 200, contentType: "audio/mpeg", body: "fixture audio")
        case ("fixtures.feedhouse.example", .storageFull)
            where url.pathExtension == "mp3":
            return FixtureResponse(status: 200, contentType: "audio/mpeg", body: "fixture audio")
        default:
            return nil
        }
    }
}

extension UITestFixtureCatalog {
    /// Twenty minutes on four subjects, five minutes each, so chapters made from it start at 5, 10 and 15 minutes.
    /// Each minute takes ten of its subject's twelve sentences, so minutes on one subject still differ.
    static let topicTranscript: TranscriptDocument = {
        let subjects = [
            [
                "Our sourdough starter needs feeding twice a day with flour and water.",
                "The dough rests overnight in the fridge so the flavour gets deeper.",
                "A hot cast iron pot gives the loaf that crackly crust.",
                "Score the top with a razor right before it goes into the oven.",
                "Rye flour makes the crumb denser and a little sour.",
                "Too much yeast and the bread collapses while it bakes.",
                "Knead until the dough is smooth and springs back when you press it.",
                "Steam in the first twenty minutes lets the loaf rise fully.",
                "Let the bread cool for an hour before you slice it.",
                "Whole wheat flour soaks up more water than white flour.",
                "Salt slows the yeast down, so add it after the first mix.",
                "A banneton basket keeps the shape while the dough proofs."
            ],
            [
                "The striker scored twice in the second half of the match.",
                "Their goalkeeper saved a penalty in the final minute.",
                "The coach changed the formation to three at the back.",
                "The referee showed a red card after a late tackle.",
                "The league table is so close that every point matters now.",
                "Their midfield controlled possession for the whole first half.",
                "The winger crossed the ball and the defender headed it away.",
                "Fans sang in the stadium long after the final whistle.",
                "The transfer window closes before the next home game.",
                "An injury to the captain could change the whole season.",
                "The team pressed high and won the ball near the box.",
                "Extra time ended level, so the cup tie went to penalties."
            ],
            [
                "The space telescope sent back images of a distant galaxy.",
                "Its mirror has to stay colder than minus two hundred degrees.",
                "Astronomers found water vapour in the atmosphere of an exoplanet.",
                "The rocket launch was delayed twice because of high winds.",
                "Infrared light lets the telescope see through clouds of dust.",
                "The orbit sits a million and a half kilometres from Earth.",
                "Engineers unfolded the sunshield one layer at a time.",
                "Some of those galaxies formed just after the big bang.",
                "The spectrometer splits starlight into its colours.",
                "A meteoroid hit one of the mirror segments last year.",
                "Mission control uploads new observation plans every week.",
                "The data shows stars forming inside the nebula."
            ],
            [
                "Tomatoes need at least six hours of sun a day.",
                "Compost the fallen leaves to feed the soil next spring.",
                "Slugs ate half of the lettuce seedlings this week.",
                "Water the roots early in the morning, not the leaves.",
                "Raised beds warm up faster after the winter.",
                "Prune the roses back hard at the end of the season.",
                "Mulch keeps the weeds down and the soil moist.",
                "Plant the garlic cloves pointy end up in the autumn.",
                "Bees love the lavender along the garden path.",
                "Clay soil drains badly, so mix in some grit.",
                "The apple tree needs another variety nearby to pollinate.",
                "Harvest the potatoes once the plants start to die back."
            ]
        ]
        let segments = (0 ..< 200).map { index in
            let sentences = subjects[index / 50]
            let start = Double(index) * 6
            return TranscriptSegment(start: start, end: start + 5.5, text: sentences[index * 7 % sentences.count])
        }
        return TranscriptDocument(source: .onDevice(engine: "Fixture"), language: "en", segments: segments, createdAt: .now)
    }()
}
#endif
