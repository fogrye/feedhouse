import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

@MainActor
final class PodcastGUIDSettingsTests: XCTestCase {
    private let feedURL = URL(string: "https://example.com/show.xml")!

    func testSettingsMoveWhenAFeedStartsDeclaringItsGUID() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let defaults = try makeIsolatedDefaults()
        var reported: [String: String] = [:]
        store.onPodcastGUIDsChanged = { changes in
            reported.merge(changes) { _, new in new }
            SyncedSettings.movePodcastSettings(changes, in: defaults)
        }
        let feedID = try await store.followNew(podcast(declaredGUID: nil))
        let derived = PodcastGUID.derived(from: feedURL)
        XCTAssertEqual(store.podcast(feedID: feedID)?.podcastGUID, derived)
        NotificationPreferences.setEnabled(true, podcastGUID: derived, in: defaults)
        NotificationPreferences.setEnabled(true, podcastGUID: "someone-else", in: defaults)
        DownloadPreferences.setAutoDownload(false, podcastGUID: derived, onWithoutChoice: true, in: defaults)
        let includedAt = Date(timeIntervalSince1970: 1_800_000_000)
        DownloadPreferences.setIncludedPodcasts([derived: includedAt], in: defaults)

        let declared = "917393e3-1b1e-5cef-ace4-edaa54e1f810"
        try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcast(declaredGUID: declared), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )

        XCTAssertEqual(store.podcast(feedID: feedID)?.podcastGUID, declared)
        XCTAssertEqual(reported, [derived: declared])
        XCTAssertEqual(NotificationPreferences.enabledPodcasts(in: defaults), [declared, "someone-else"])
        XCTAssertEqual(
            DownloadPreferences.decodeExcludedPodcasts(defaults.data(forKey: DownloadPreferences.excludedPodcastsKey)),
            [declared]
        )
        XCTAssertEqual(
            DownloadPreferences.decodeIncludedPodcasts(defaults.data(forKey: DownloadPreferences.includedPodcastsKey)),
            [declared: includedAt]
        )

        // The same GUID on the next refresh moves nothing.
        reported = [:]
        try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcast(declaredGUID: declared), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertTrue(reported.isEmpty)
    }

    func testDeclaringTheSameGUIDAsTheDerivedOneMovesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        var reported: [String: String] = [:]
        store.onPodcastGUIDsChanged = { reported.merge($0) { _, new in new } }
        let feedID = try await store.followNew(podcast(declaredGUID: nil))
        try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast(declaredGUID: PodcastGUID.derived(from: feedURL)), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertTrue(reported.isEmpty)
    }

    func testMovingGUIDsRewritesGroupsAndDismissedBanners() throws {
        let defaults = try makeIsolatedDefaults()
        let group = PodcastGroup(name: "Mix", podcastGUIDs: ["old", "keep", "new"])
        defaults.set(GroupPreferences.encode([group]), forKey: GroupPreferences.groupsKey)
        defaults.set(GroupPreferences.encode(["old", "other"]), forKey: GroupPreferences.dismissedBannersKey)
        PlaybackPreferences.setPodcastRates(["old": 1.5, "other": 2], in: defaults)
        PodcastSectionOverride.setOverrides(
            ["old": PodcastSectionOverride(insertedAds: .play), "other": PodcastSectionOverride(promotions: .skip)],
            in: defaults
        )

        SyncedSettings.movePodcastSettings(["old": "new"], in: defaults)

        let groups = GroupPreferences.decodeGroups(defaults.data(forKey: GroupPreferences.groupsKey))
        XCTAssertEqual(groups.first?.podcastGUIDs, ["new", "keep"])
        XCTAssertEqual(
            GroupPreferences.decodeStrings(defaults.data(forKey: GroupPreferences.dismissedBannersKey)),
            ["new", "other"]
        )
        XCTAssertEqual(PlaybackPreferences.podcastRates(in: defaults), ["new": 1.5, "other": 2])
        XCTAssertEqual(PodcastSectionOverride.overrides(in: defaults), [
            "new": PodcastSectionOverride(insertedAds: .play), "other": PodcastSectionOverride(promotions: .skip),
        ])
    }

    private func podcast(declaredGUID: String?) -> Podcast {
        Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Show", declaredGUID: declaredGUID,
            episodes: [Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!)]
        )
    }
}
