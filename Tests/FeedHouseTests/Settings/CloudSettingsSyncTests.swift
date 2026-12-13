import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

@MainActor
final class CloudSettingsSyncTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = try makeIsolatedDefaults()
    }

    func testStartTakesICloudValuesAndPushesLocalOnes() {
        let cloud = MemoryCloudStore()
        cloud.set(true, forKey: DownloadPreferences.autoDownloadKey)
        defaults.set(false, forKey: DownloadPreferences.autoDownloadKey)
        defaults.set(DownloadExpiry.ninetyDays.rawValue, forKey: DownloadPreferences.expiryKey)
        defaults.set(Data("device only".utf8), forKey: DownloadPreferences.handledKey)

        let sync = CloudSettingsSync(keys: DownloadPreferences.syncedKeys, defaults: defaults, cloud: cloud)
        sync.start()

        XCTAssertTrue(defaults.bool(forKey: DownloadPreferences.autoDownloadKey), "iCloud wins on start")
        XCTAssertEqual(cloud.object(forKey: DownloadPreferences.expiryKey) as? String, DownloadExpiry.ninetyDays.rawValue)
        XCTAssertNil(cloud.object(forKey: DownloadPreferences.handledKey), "which episodes were handled stays per device")
    }

    func testLocalChangesPushAndExternalChangesPull() {
        let cloud = MemoryCloudStore()
        let sync = CloudSettingsSync(keys: DownloadPreferences.syncedKeys, defaults: defaults, cloud: cloud)
        sync.start()

        defaults.set(false, forKey: DownloadPreferences.wifiOnlyKey)
        sync.push()
        XCTAssertEqual(cloud.object(forKey: DownloadPreferences.wifiOnlyKey) as? Bool, false)

        cloud.set(true, forKey: DownloadPreferences.chargingOnlyKey)
        sync.receiveExternalChange([DownloadPreferences.chargingOnlyKey, "unrelated"])
        XCTAssertTrue(defaults.bool(forKey: DownloadPreferences.chargingOnlyKey))
        XCTAssertNil(defaults.object(forKey: "unrelated"))
    }

    func testNothingLeavesTheDeviceUnlessRunning() {
        let cloud = MemoryCloudStore()
        let sync = CloudSettingsSync(keys: DownloadPreferences.syncedKeys, defaults: defaults, cloud: cloud)
        defaults.set(false, forKey: DownloadPreferences.wifiOnlyKey)
        sync.push()
        XCTAssertNil(cloud.object(forKey: DownloadPreferences.wifiOnlyKey), "iCloud Backup is off until started")

        sync.start()
        sync.stop()
        defaults.set(true, forKey: DownloadPreferences.chargingOnlyKey)
        sync.push()
        XCTAssertNil(cloud.object(forKey: DownloadPreferences.chargingOnlyKey))
        cloud.set(false, forKey: DownloadPreferences.chargingOnlyKey)
        sync.receiveExternalChange([DownloadPreferences.chargingOnlyKey])
        XCTAssertTrue(defaults.bool(forKey: DownloadPreferences.chargingOnlyKey))
    }

    func testPerPodcastChoicesFollowThePodcastAcrossLibrariesWithDifferentFeedIDs() async throws {
        let directory = try makeTemporaryDirectory()
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Shared", declaredGUID: "6f1c7f2e-0000-5000-8000-000000000001",
            episodes: [Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!)]
        )
        let phone = try await LibraryStore.open(storeURL: directory.appendingPathComponent("phone.store"))
        let tablet = try await LibraryStore.open(storeURL: directory.appendingPathComponent("tablet.store"))
        let phoneFeed = try await phone.followNew(podcast)
        let tabletFeed = try await tablet.followNew(podcast)
        XCTAssertNotEqual(phoneFeed, tabletFeed, "each library makes its own feed ID")
        XCTAssertEqual(phone.podcast(feedID: phoneFeed)?.podcastGUID, tablet.podcast(feedID: tabletFeed)?.podcastGUID)

        let tabletDefaults = try makeIsolatedDefaults()
        let cloud = MemoryCloudStore()
        let phoneSync = CloudSettingsSync(keys: SyncedSettings.keys, defaults: defaults, cloud: cloud)
        let tabletSync = CloudSettingsSync(keys: SyncedSettings.keys, defaults: tabletDefaults, cloud: cloud)
        phoneSync.start()
        tabletSync.start()

        let phoneNotifications = EpisodeNotificationService(libraryStore: phone, center: nil, defaults: defaults)
        NotificationPreferences.setEnabled(
            true, podcastGUID: try XCTUnwrap(phone.podcast(feedID: phoneFeed)).podcastGUID, in: defaults
        )
        DownloadPreferences.setAutoDownload(
            false, podcastGUID: try XCTUnwrap(phone.podcast(feedID: phoneFeed)).podcastGUID,
            onWithoutChoice: true, in: defaults
        )
        phoneSync.push()
        tabletSync.receiveExternalChange(SyncedSettings.keys)

        XCTAssertTrue(phoneNotifications.isEnabled(phoneFeed))
        let tabletNotifications = EpisodeNotificationService(libraryStore: tablet, center: nil, defaults: tabletDefaults)
        XCTAssertTrue(tabletNotifications.isEnabled(tabletFeed))
        XCTAssertEqual(tabletNotifications.enabledFeeds, [tabletFeed])
        let excluded = DownloadPreferences(defaults: tabletDefaults).excludedPodcasts
        XCTAssertTrue(excluded.contains(try XCTUnwrap(tablet.podcast(feedID: tabletFeed)).podcastGUID))
    }

    func testSettingsSyncListLeavesPerDeviceKeysOut() {
        XCTAssertTrue(SyncedSettings.keys.isSuperset(of: DownloadPreferences.syncedKeys))
        for key in [
            DownloadPreferences.handledKey, DownloadPreferences.autoDownloadSinceKey,
            ICloudBackupService.enabledKey, AddPodcastViewModel.recentSearchesKey,
        ] {
            XCTAssertFalse(SyncedSettings.keys.contains(key), key)
        }
        // Per-podcast choices name podcasts by their shared guid, so they sync live with everything else.
        XCTAssertTrue(SyncedSettings.keys.contains(NotificationPreferences.enabledPodcastsKey))
        XCTAssertTrue(SyncedSettings.keys.contains(DownloadPreferences.excludedPodcastsKey))
        XCTAssertTrue(SyncedSettings.keys.contains(DownloadPreferences.includedPodcastsKey))
        XCTAssertTrue(SyncedSettings.keys.contains(DownloadPreferences.upNextKey))
        XCTAssertTrue(SyncedSettings.keys.contains(PlaybackPreferences.defaultRateKey))
        XCTAssertTrue(SyncedSettings.keys.contains(PlaybackPreferences.podcastRatesKey))
        XCTAssertTrue(SyncedSettings.keys.contains(PlaybackPreferences.learnsPodcastRatesKey))
        // What the app has learned so far is per device.
        XCTAssertFalse(SyncedSettings.keys.contains(PlaybackPreferences.podcastRateChoicesKey))
    }
}

@MainActor
private final class MemoryCloudStore: CloudKeyValueStore {
    private var values: [String: Any] = [:]

    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func synchronize() -> Bool { true }
}
