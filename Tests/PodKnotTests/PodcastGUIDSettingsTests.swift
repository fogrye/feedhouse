import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

@MainActor
final class PodcastGUIDSettingsTests: XCTestCase {
    private let feedURL = URL(string: "https://example.com/show.xml")!

    func testSettingsMoveWhenAFeedStartsDeclaringItsGUID() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        var reported: [String: String] = [:]
        store.onPodcastGUIDsChanged = { changes in
            reported.merge(changes) { _, new in new }
            SyncedSettings.movePodcastSettings(changes, in: defaults)
        }
        guard case let .followed(feedID) = try await store.follow(podcast(declaredGUID: nil)) else {
            return XCTFail("Expected a followed podcast")
        }
        let derived = PodcastGUID.derived(from: feedURL)
        XCTAssertEqual(store.podcast(feedID: feedID)?.podcastGUID, derived)
        NotificationPreferences.setEnabled(true, podcastGUID: derived, in: defaults)
        NotificationPreferences.setEnabled(true, podcastGUID: "someone-else", in: defaults)
        DownloadPreferences.setAutoDownload(false, podcastGUID: derived, in: defaults)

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
        guard case let .followed(feedID) = try await store.follow(podcast(declaredGUID: nil)) else {
            return XCTFail("Expected a followed podcast")
        }
        try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast(declaredGUID: PodcastGUID.derived(from: feedURL)), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertTrue(reported.isEmpty)
    }

    private func podcast(declaredGUID: String?) -> Podcast {
        Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Show", declaredGUID: declaredGUID,
            episodes: [Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!)]
        )
    }
}
