import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore
import Synchronization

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
        let defaults = try makeIsolatedDefaults()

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
        let defaults = try makeIsolatedDefaults()
        let other = FeedID(rawValue: "https://example.com/other.xml")

        DownloadPreferences.setAutoDownload(false, podcastGUID: "guid-feed", in: defaults)
        DownloadPreferences.setAutoDownload(false, podcastGUID: "guid-other", in: defaults)
        DownloadPreferences.setAutoDownload(true, podcastGUID: "guid-other", in: defaults)
        let excluded = DownloadPreferences(defaults: defaults).excludedPodcasts
        XCTAssertEqual(excluded, ["guid-feed"])

        let feeds = DownloadAutomationPolicy.autoDownloadFeeds(
            [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")], excluding: excluded
        )
        XCTAssertEqual(feeds, [other])
        let candidates = DownloadAutomationPolicy.autoDownloadCandidates(
            episodes: [episode("a", published: now), episode("b", feed: other, published: now)],
            followedFeeds: feeds,
            since: now.addingTimeInterval(-day),
            handled: [],
            tracked: []
        )
        XCTAssertEqual(candidates.map(\.id.guid), ["b"])
    }

    // MARK: Group download overrides

    private func overrideGroup(
        _ name: String, guids: [String], autoDownload: Bool = true, keep: Int = 3, wifiOnly: Bool = true,
        enabledAt: Date? = nil
    ) -> PodcastGroup {
        PodcastGroup(
            name: name, podcastGUIDs: guids,
            downloads: GroupDownloadSettings(
                autoDownload: autoDownload, keepLatest: keep, wifiOnly: wifiOnly,
                enabledAt: enabledAt ?? now.addingTimeInterval(-10 * day)
            )
        )
    }

    private func online(expensive: Bool = false, power: MaintenanceEnvironmentSnapshot.Power = .battery)
        -> MaintenanceEnvironmentSnapshot {
        var environment = MaintenanceEnvironmentSnapshot()
        environment.networkSatisfied = true
        environment.networkExpensive = expensive
        environment.power = power
        return environment
    }

    func testOverridesCoverFollowedPodcastsOfGroupsWithTheirOwnDownloadSettings() {
        let other = FeedID(rawValue: "https://example.com/other.xml")
        let overrides = GroupDownloadOverrides(
            groups: [
                overrideGroup("Mine", guids: ["guid-feed", "guid-gone"]),
                PodcastGroup(name: "Default settings", podcastGUIDs: ["guid-other"]),
            ],
            podcasts: [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")]
        )

        XCTAssertEqual(overrides.feedIDs, [feed])
        XCTAssertFalse(overrides.isEmpty)
        XCTAssertTrue(GroupDownloadOverrides(groups: [], podcasts: [podcast(feed, guid: "guid-feed")]).isEmpty)
    }

    func testGroupOverrideDownloadsWhileTheGlobalSwitchIsOff() throws {
        let overrides = GroupDownloadOverrides(
            groups: [overrideGroup("Mine", guids: ["guid-feed"])], podcasts: [podcast(feed, guid: "guid-feed")]
        )
        let entry = try XCTUnwrap(overrides.entries[feed])
        let preferences = DownloadPreferences(autoDownload: false)

        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(preferences, environment: online()))
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(entry, preferences: preferences, environment: online()))
        // Excluding the podcast from the global switch doesn't matter: its groups decide.
        XCTAssertEqual(overrides.feedIDs, [feed])
    }

    func testGroupOverrideCombinesGroupsByAnyOnMaxKeepEarliestStartAndWiFiUnlessAllAllowCellular() throws {
        let early = now.addingTimeInterval(-20 * day)
        let late = now.addingTimeInterval(-5 * day)
        let podcasts = [podcast(feed, guid: "guid-feed")]
        let combined = try XCTUnwrap(GroupDownloadOverrides(
            groups: [
                overrideGroup("Off", guids: ["guid-feed"], autoDownload: false, keep: 5, wifiOnly: false, enabledAt: late),
                overrideGroup("On", guids: ["guid-feed"], autoDownload: true, keep: 2, wifiOnly: false, enabledAt: early),
            ],
            podcasts: podcasts
        ).entries[feed])

        XCTAssertTrue(combined.autoDownload)
        XCTAssertEqual(combined.keepLatest, 5)
        XCTAssertEqual(combined.since, early)
        XCTAssertTrue(combined.allowsCellular)

        let wifi = try XCTUnwrap(GroupDownloadOverrides(
            groups: [
                overrideGroup("Cellular", guids: ["guid-feed"], wifiOnly: false),
                overrideGroup("Wi-Fi", guids: ["guid-feed"], wifiOnly: true),
            ],
            podcasts: podcasts
        ).entries[feed])
        XCTAssertFalse(wifi.allowsCellular)

        let preferences = DownloadPreferences(autoDownload: false, wifiOnly: false)
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(
            wifi, preferences: preferences, environment: online(expensive: true)
        ))
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(
            wifi, preferences: preferences, environment: online(expensive: false)
        ))
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(
            combined, preferences: preferences, environment: online(expensive: true)
        ))
        // Nothing without a network, and nothing when no overriding group wants downloads.
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(
            combined, preferences: preferences, environment: MaintenanceEnvironmentSnapshot()
        ))
        let off = try XCTUnwrap(GroupDownloadOverrides(
            groups: [overrideGroup("Off", guids: ["guid-feed"], autoDownload: false)], podcasts: podcasts
        ).entries[feed])
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(off, preferences: preferences, environment: online()))
    }

    func testGroupOverrideStillHonorsChargingOnly() throws {
        let overrides = GroupDownloadOverrides(
            groups: [overrideGroup("Mine", guids: ["guid-feed"], wifiOnly: false)],
            podcasts: [podcast(feed, guid: "guid-feed")]
        )
        let entry = try XCTUnwrap(overrides.entries[feed])
        let preferences = DownloadPreferences(autoDownload: false, chargingOnly: true)

        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(
            entry, preferences: preferences, environment: online(power: .battery)
        ))
        XCTAssertTrue(DownloadAutomationPolicy.mayDownloadAutomatically(
            entry, preferences: preferences, environment: online(power: .charging)
        ))
    }

    func testGroupCandidatesAreTheNewestKeptUnlistenedEpisodesAfterTheEarliestStart() throws {
        let other = FeedID(rawValue: "https://example.com/other.xml")
        let since = now.addingTimeInterval(-10 * day)
        let overrides = GroupDownloadOverrides(
            groups: [overrideGroup("Mine", guids: ["guid-feed"], keep: 2, enabledAt: since)],
            podcasts: [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")]
        )
        let episodes = [
            episode("a", published: now.addingTimeInterval(-1 * day)),
            episode("b", published: now.addingTimeInterval(-2 * day)),
            episode("c", published: now.addingTimeInterval(-3 * day)),
            episode("beforeStart", published: since.addingTimeInterval(-day)),
            episode("listened", published: now, furthest: 30),
            episode("elsewhere", feed: other, published: now),
        ]

        let candidates = DownloadAutomationPolicy.groupAutoDownloadCandidates(
            episodes: episodes, feeds: overrides.entries, handled: [], tracked: []
        )
        XCTAssertEqual(candidates.map(\.id.guid), ["a", "b"])

        // A download the feed already holds counts toward what it keeps, so a third one isn't started.
        let held = DownloadAutomationPolicy.groupAutoDownloadCandidates(
            episodes: [episode("a", published: now.addingTimeInterval(-day), downloaded: true)] + episodes.dropFirst(),
            feeds: overrides.entries, handled: [], tracked: []
        )
        XCTAssertEqual(held.map(\.id.guid), ["b"])

        // Handled (removed by the listener) and tracked (in flight) episodes aren't started again.
        let skipped = DownloadAutomationPolicy.groupAutoDownloadCandidates(
            episodes: episodes, feeds: overrides.entries, handled: [id("a")], tracked: [id("b")]
        )
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertTrue(DownloadAutomationPolicy.groupAutoDownloadCandidates(
            episodes: episodes, feeds: [:], handled: [], tracked: []
        ).isEmpty)
    }

    func testGroupCleanupRemovesPlayedDownloadsOutsideTheLatestKeptEpisodes() {
        let other = FeedID(rawValue: "https://example.com/other.xml")
        let overrides = GroupDownloadOverrides(
            groups: [overrideGroup("Mine", guids: ["guid-feed"], keep: 2)],
            podcasts: [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")]
        )
        let played = now.addingTimeInterval(-3600)
        let episodes = [
            episode("latestPlayed", published: now.addingTimeInterval(-1 * day), downloaded: true, completedAt: played),
            episode("latestUnplayed", published: now.addingTimeInterval(-2 * day), downloaded: true),
            episode("olderPlayed", published: now.addingTimeInterval(-3 * day), downloaded: true, completedAt: played),
            episode("olderUnplayed", published: now.addingTimeInterval(-4 * day), downloaded: true),
            episode("olderCurrent", published: now.addingTimeInterval(-5 * day), downloaded: true, completedAt: played),
            episode("olderNotDownloaded", published: now.addingTimeInterval(-6 * day), completedAt: played),
            episode("elsewherePlayed", feed: other, published: now.addingTimeInterval(-9 * day), downloaded: true,
                    completedAt: played),
        ]

        let removed = DownloadAutomationPolicy.groupPlayedCleanup(
            episodes: episodes, overrides: overrides, current: id("olderCurrent")
        )
        XCTAssertEqual(removed, [id("olderPlayed")])
        XCTAssertTrue(DownloadAutomationPolicy.groupPlayedCleanup(
            episodes: episodes, overrides: GroupDownloadOverrides(), current: nil
        ).isEmpty)
    }

    func testOtherPodcastsBehaveAsBeforeAndOverriddenOnesSkipTheGlobalPlayedCleanup() {
        let other = FeedID(rawValue: "https://example.com/other.xml")
        let playedLongAgo = now.addingTimeInterval(-2 * day)
        let episodes = [
            episode("overridden", downloaded: true, completedAt: playedLongAgo),
            episode("regular", feed: other, downloaded: true, completedAt: playedLongAgo),
            episode("overriddenExpired", downloaded: true),
        ]
        let preferences = DownloadPreferences(playedCleanup: .afterOneDay, expiry: .thirtyDays)
        let downloadedAt: [String: Date] = ["overriddenExpired": now.addingTimeInterval(-31 * day)]
        func expired(overridden: Set<FeedID>) -> Set<String> {
            Set(DownloadAutomationPolicy.expiredDownloads(
                episodes: episodes, downloadedAt: { downloadedAt[$0.guid] }, current: nil, queued: [],
                preferences: preferences, now: now, overridden: overridden
            ).map(\.guid))
        }

        XCTAssertEqual(expired(overridden: []), ["overridden", "regular", "overriddenExpired"])
        // The groups' own cleanup replaces the played setting for the overridden podcast; the expiry stays.
        XCTAssertEqual(expired(overridden: [feed]), ["regular", "overriddenExpired"])

        // Podcasts outside every override still follow the global switch and exclusions.
        let overrides = GroupDownloadOverrides(
            groups: [overrideGroup("Mine", guids: ["guid-feed"])],
            podcasts: [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")]
        )
        let globalFeeds = DownloadAutomationPolicy.autoDownloadFeeds(
            [podcast(feed, guid: "guid-feed"), podcast(other, guid: "guid-other")], excluding: []
        ).subtracting(overrides.feedIDs)
        XCTAssertEqual(globalFeeds, [other])
        XCTAssertFalse(DownloadAutomationPolicy.mayDownloadAutomatically(
            DownloadPreferences(autoDownload: false), environment: online()
        ))
    }

    func testTransferTextKeepsOneUnitWhenBothFiguresShareIt() {
        XCTAssertEqual(DownloadsViewModel.transferText(written: 24_000_000, expected: 52_000_000), "24 of 52 MB")
        XCTAssertEqual(DownloadsViewModel.transferText(written: 500_000, expected: 52_000_000), "500 KB of 52 MB")
    }

    @MainActor
    func testUndoRestoresRowsAndTimeoutRemovesDownloads() async throws {
        let directory = try makeTemporaryDirectory()
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Downloads",
            episodes: [Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!)]
        )
        let feedID = try await store.followNew(podcast)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let service = try makeDownloadService(
            library: store, directory: directory.appendingPathComponent("Downloads"), freeBytes: { 1_000_000_000 }
        )
        let episode = try XCTUnwrap(store.episode(id: episodeID))
        try await service.applyFixture(.downloaded(Data("audio".utf8)), to: episode)
        XCTAssertNotNil(store.downloads[episodeID])

        // The toast's wait ends only when the test says so: undo cancels the first one, the second runs out.
        let toast = ToastTimer()
        let viewModel = DownloadsViewModel(sleep: { _ in try await toast.wait() })

        viewModel.remove([episodeID], downloads: service)
        XCTAssertEqual(viewModel.removalMessage, "Removed 1 download")
        XCTAssertTrue(viewModel.items(in: service, libraryStore: store).isEmpty)
        viewModel.undoRemoval()
        XCTAssertNil(viewModel.removalMessage)
        XCTAssertEqual(viewModel.items(in: service, libraryStore: store).map(\.episodeID), [episodeID])
        XCTAssertNotNil(store.downloads[episodeID])

        viewModel.remove([episodeID], downloads: service)
        XCTAssertNotNil(store.downloads[episodeID])
        toast.expire()
        await waitUntil { store.downloads[episodeID] == nil }
        XCTAssertNil(viewModel.removalMessage)
    }

    private func id(_ guid: String, feed: FeedID? = nil) -> EpisodeID {
        EpisodeID(feedID: feed ?? self.feed, guid: guid)
    }

    private func podcast(_ feed: FeedID, guid: String) -> StoredPodcast {
        let url = URL(string: feed.rawValue)!
        return StoredPodcast(
            feedID: feed, requestedURL: url, effectiveURL: url, title: guid, author: nil, description: nil,
            artworkURL: nil, websiteURL: nil, categories: [], copyright: nil, podcastGUID: guid
        )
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

/// A toast timer the test runs out by hand. Waits end when it expires or when their task is cancelled.
private final class ToastTimer: Sendable {
    private let state = Mutex((expired: false, waiters: [UUID: CheckedContinuation<Void, Error>]()))

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let outcome: Result<Void, Error>? = state.withLock { value in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if value.expired { return .success(()) }
                    value.waiters[id] = continuation
                    return nil
                }
                if let outcome { continuation.resume(with: outcome) }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    func expire() {
        let waiters = state.withLock { value in
            value.expired = true
            defer { value.waiters.removeAll() }
            return Array(value.waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }
}
