import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class DownloadAutomationTests: XCTestCase {
    private let feed = FeedID(rawValue: "https://example.com/feed.xml")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    func testCandidatesAreNewUnlistenedEpisodesFromFollowedFeedsCappedPerFeed() {
        let since = now.addingTimeInterval(-10 * day)
        let episodes = [
            episode("old", published: since.addingTimeInterval(-day)),
            episode("listened", published: now.addingTimeInterval(-day), furthest: 30),
            episode("downloaded", published: now.addingTimeInterval(-day), downloaded: true),
            episode("handled", published: now.addingTimeInterval(-day)),
            episode("tracked", published: now.addingTimeInterval(-day)),
            episode("a", published: now.addingTimeInterval(-1 * day)),
            episode("b", published: now.addingTimeInterval(-2 * day)),
            episode("c", published: now.addingTimeInterval(-3 * day)),
            episode("d", published: now.addingTimeInterval(-4 * day)),
            episode("unfollowed", feed: FeedID(rawValue: "https://example.com/other.xml"), published: now),
        ]

        let candidates = DownloadAutomationPolicy.autoDownloadCandidates(
            episodes: episodes,
            followedFeeds: [feed],
            since: since,
            handled: [id("handled")],
            tracked: [id("tracked")]
        )

        XCTAssertEqual(candidates.map(\.id.guid), ["a", "b", "c"])
    }

    func testAutomaticDownloadsHonorWiFiAndChargingSettings() {
        var environment = MaintenanceEnvironmentSnapshot()
        environment.networkSatisfied = true
        environment.networkExpensive = true
        environment.power = .battery
        var preferences = DownloadPreferences(autoDownload: true, wifiOnly: true, chargingOnly: false)

        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment))
        preferences.wifiOnly = false
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment))
        preferences.chargingOnly = true
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment))
        environment.power = .charging
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment))
        preferences.autoDownload = false
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: environment))
    }

    func testCleanupRemovesPlayedAndExpiredDownloadsButKeepsCurrentAndQueuedUnplayed() {
        let preferences = DownloadPreferences(playedCleanup: .afterOneDay, expiry: .thirtyDays)
        let episodes = [
            episode("playedLongAgo", downloaded: true, completedAt: now.addingTimeInterval(-2 * day)),
            episode("playedRecently", downloaded: true, completedAt: now.addingTimeInterval(-3600)),
            episode("playedCurrent", downloaded: true, completedAt: now.addingTimeInterval(-2 * day)),
            episode("expired", downloaded: true),
            episode("expiredQueued", downloaded: true),
            episode("fresh", downloaded: true),
            episode("notDownloaded", completedAt: now.addingTimeInterval(-2 * day)),
        ]
        let downloadedAt: [String: Date] = [
            "expired": now.addingTimeInterval(-31 * day),
            "expiredQueued": now.addingTimeInterval(-31 * day),
            "fresh": now.addingTimeInterval(-day),
        ]

        let expired = DownloadAutomationPolicy.expiredDownloads(
            episodes: episodes,
            downloadedAt: { downloadedAt[$0.guid] },
            current: id("playedCurrent"),
            queued: [id("expiredQueued")],
            preferences: preferences,
            now: now
        )

        XCTAssertEqual(Set(expired.map(\.guid)), ["playedLongAgo", "expired"])
    }

    func testCleanupDoesNothingWhenSettingsAreNever() {
        let expired = DownloadAutomationPolicy.expiredDownloads(
            episodes: [episode("played", downloaded: true, completedAt: .distantPast)],
            downloadedAt: { _ in .distantPast },
            current: nil,
            queued: [],
            preferences: DownloadPreferences(playedCleanup: .never, expiry: .never),
            now: now
        )
        XCTAssertTrue(expired.isEmpty)
    }

    func testPreferencesDefaultToWiFiOnlyAndCleanup() throws {
        let suite = "DownloadAutomationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(DownloadPreferences(defaults: defaults), DownloadPreferences())
        XCTAssertEqual(DownloadPreferences().playedCleanup, .afterOneDay)
        XCTAssertEqual(DownloadPreferences().expiry, .thirtyDays)
        defaults.set(true, forKey: DownloadPreferences.autoDownloadKey)
        defaults.set(false, forKey: DownloadPreferences.wifiOnlyKey)
        defaults.set(PlayedDownloadCleanup.afterOneWeek.rawValue, forKey: DownloadPreferences.playedCleanupKey)
        defaults.set(DownloadExpiry.ninetyDays.rawValue, forKey: DownloadPreferences.expiryKey)

        let preferences = DownloadPreferences(defaults: defaults)
        XCTAssertTrue(preferences.autoDownload)
        XCTAssertFalse(preferences.wifiOnly)
        XCTAssertEqual(preferences.playedCleanup, .afterOneWeek)
        XCTAssertEqual(preferences.expiry, .ninetyDays)
    }

    func testPodcastsCanBeLeftOutOfAutoDownload() throws {
        let suite = "DownloadAutomationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = FeedID(rawValue: "https://example.com/other.xml")

        DownloadPreferences.setAutoDownload(false, podcastGUID: "guid-feed", in: defaults)
        DownloadPreferences.setAutoDownload(false, podcastGUID: "guid-other", in: defaults)
        DownloadPreferences.setAutoDownload(true, podcastGUID: "guid-other", in: defaults)
        let excluded = DownloadPreferences(defaults: defaults).excludedPodcasts
        XCTAssertEqual(excluded, ["guid-feed"])

        let guids = [feed: "guid-feed", other: "guid-other"]
        let candidates = DownloadAutomationPolicy.autoDownloadCandidates(
            episodes: [episode("a", published: now), episode("b", feed: other, published: now)],
            followedFeeds: Set([feed, other].filter { !excluded.contains(guids[$0]!) }),
            since: now.addingTimeInterval(-day),
            handled: [],
            tracked: []
        )
        XCTAssertEqual(candidates.map(\.id.guid), ["b"])
    }

    func testTransferTextKeepsOneUnitWhenBothFiguresShareIt() {
        XCTAssertEqual(DownloadsViewModel.transferText(written: 24_000_000, expected: 52_000_000), "24 of 52 MB")
        XCTAssertEqual(DownloadsViewModel.transferText(written: 500_000, expected: 52_000_000), "500 KB of 52 MB")
    }

    @MainActor
    func testUndoRestoresRowsAndTimeoutRemovesDownloads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Downloads",
            episodes: [Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!)]
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else { return XCTFail("follow failed") }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let service = try DownloadService(
            library: store,
            directory: directory.appendingPathComponent("Downloads"),
            sessionConfiguration: .ephemeral,
            freeBytes: { 1_000_000_000 }
        )
        let episode = try XCTUnwrap(store.episode(id: episodeID))
        try await service.applyFixture(.downloaded(Data("audio".utf8)), to: episode)
        XCTAssertNotNil(store.snapshot.downloads[episodeID])

        // A short toast: undo cancels the first removal's wait, the second runs out.
        let viewModel = DownloadsViewModel(sleep: { _ in try await Task.sleep(for: .milliseconds(200)) })

        viewModel.remove([episodeID], downloads: service)
        XCTAssertEqual(viewModel.removalMessage, "Removed 1 download")
        XCTAssertTrue(viewModel.items(in: service, libraryStore: store).isEmpty)
        viewModel.undoRemoval()
        XCTAssertNil(viewModel.removalMessage)
        XCTAssertEqual(viewModel.items(in: service, libraryStore: store).map(\.episodeID), [episodeID])
        XCTAssertNotNil(store.snapshot.downloads[episodeID])

        viewModel.remove([episodeID], downloads: service)
        for _ in 0..<150 where store.snapshot.downloads[episodeID] != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(store.snapshot.downloads[episodeID])
        XCTAssertNil(viewModel.removalMessage)
    }

    @MainActor
    func testStorageBlockedDownloadsResumeOnlyAfterSpaceIsFreed() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Downloads",
            episodes: [Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!)]
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else { return XCTFail("follow failed") }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let free = FreeBytes(100)
        let service = try DownloadService(
            library: store,
            directory: directory.appendingPathComponent("Downloads"),
            sessionConfiguration: .ephemeral,
            freeBytes: { free.value }
        )
        try await service.applyFixture(.failed(.storageFull), to: XCTUnwrap(store.episode(id: episodeID)))

        free.value = 10_000
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertEqual(service.items[episodeID]?.state, .failed(.storageFull), "first sighting records the baseline")
        free.value = 10_400
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertEqual(service.items[episodeID]?.state, .failed(.storageFull))
        free.value = 10_600
        service.resumeStorageBlocked(minimumFreedBytes: 500)
        XCTAssertNotEqual(service.items[episodeID]?.state, .failed(.storageFull))
        service.cancel(episodeID)
    }

    private func id(_ guid: String, feed: FeedID? = nil) -> EpisodeID {
        EpisodeID(feedID: feed ?? self.feed, guid: guid)
    }

    private func episode(
        _ guid: String,
        feed: FeedID? = nil,
        published: Date? = nil,
        furthest: TimeInterval = 0,
        downloaded: Bool = false,
        completedAt: Date? = nil
    ) -> StoredEpisode {
        StoredEpisode(
            id: id(guid, feed: feed),
            title: guid,
            author: nil,
            description: nil,
            enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
            publicationDate: published,
            duration: 60,
            artworkURL: nil,
            progress: 0,
            listening: ListeningState(
                passID: UUID(),
                furthestPosition: furthest,
                isPlayed: completedAt != nil,
                completedAt: completedAt
            ),
            controlRevision: 0,
            lastListenedAt: nil,
            download: downloaded ? DownloadMetadata(relativePath: "files/\(guid).mp3", byteCount: 10) : nil,
            chaptersData: nil
        )
    }
}


private final class FreeBytes: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64

    init(_ bytes: Int64) { self.bytes = bytes }

    var value: Int64 {
        get { lock.withLock { bytes } }
        set { lock.withLock { bytes = newValue } }
    }
}
