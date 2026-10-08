import Foundation
import XCTest
import UserNotifications
@testable import FeedHouse
import FeedHouseCore

final class EpisodeNotificationServiceTests: XCTestCase {
    private var directory: URL!
    /// Holds the notification setting for the test, which is kept outside the library.
    private var defaults: UserDefaults!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        defaults = try makeIsolatedDefaults()
    }

    /// Turns a podcast's notifications on the way the service does: the setting, then the library's state.
    @MainActor
    private func enable(_ feedID: FeedID, in store: LibraryStore) async throws {
        let guid = try XCTUnwrap(store.podcast(feedID: feedID)).podcastGUID
        NotificationPreferences.setEnabled(true, podcastGUID: guid, in: defaults)
        try await store.notificationsChanged(true, for: feedID)
        stores[feedID] = store
    }

    private var stores: [FeedID: LibraryStore] = [:]

    @MainActor
    private func notifies(_ feedID: FeedID) -> Bool {
        guard let guid = stores[feedID]?.podcast(feedID: feedID)?.podcastGUID else { return false }
        return NotificationPreferences.enabledPodcasts(in: defaults)?.contains(guid) ?? false
    }

    @MainActor
    func testSilentBaselineThenNewGUIDDeliversOnceAndRoutesWithoutPlayback() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = makeFeed(["old"])
        let feedID = try await store.followNew(feed)
        let center = RecordingEpisodeCenter()
        let notifications = EpisodeNotificationService(libraryStore: store, center: center, defaults: defaults)
        try await enable(feedID, in: store)
        try await store.commitFeedRefresh(feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: now, alertsAuthorized: true, notificationsEnabled: notifies(feedID))
        await notifications.deliverPending()
        XCTAssertTrue(center.added.isEmpty, "First ingestion establishes a silent baseline")

        let updated = makeFeed(["old", "new"])
        try await store.commitFeedRefresh(feedID: feedID, outcome: .modified(updated, FeedResponseMetadata()), at: now.addingTimeInterval(3_600), alertsAuthorized: true, notificationsEnabled: notifies(feedID))
        async let first: Void = notifications.deliverPending()
        async let second: Void = notifications.deliverPending()
        _ = await (first, second)
        XCTAssertEqual(center.added.count, 1)
        XCTAssertEqual(center.added.first?.content.title, "Example")
        XCTAssertEqual(center.added.first?.content.body, "new")
        await notifications.deliverPending()
        XCTAssertEqual(center.added.count, 1)
        notifications.receive(userInfo: center.added[0].content.userInfo)
        let newEpisode = EpisodeID(feedID: feedID, guid: "new")
        XCTAssertEqual(notifications.pendingNavigation, EpisodeNotificationRoute(feedID: feedID, episodeID: newEpisode))

        // A discovery still pending when the podcast is unfollowed is no longer eligible and never delivered.
        try await store.commitFeedRefresh(feedID: feedID, outcome: .modified(makeFeed(["old", "new", "newer"]), FeedResponseMetadata()), at: now.addingTimeInterval(7_200), alertsAuthorized: true, notificationsEnabled: notifies(feedID))
        let newer = EpisodeID(feedID: feedID, guid: "newer")
        let eligibleWhileFollowed = try await store.notificationEligibility(id: newer, enabledFeeds: [feedID])
        XCTAssertTrue(eligibleWhileFollowed)
        try await store.unfollow(feedID: feedID)
        let eligibleAfterUnfollow = try await store.notificationEligibility(id: newer, enabledFeeds: [feedID])
        XCTAssertFalse(eligibleAfterUnfollow)
        await notifications.deliverPending()
        XCTAssertEqual(center.added.count, 1)
    }

    @MainActor
    func testSuppressionAfterStartedAddLeavesNoPendingRequest() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let original = makeFeed(["old"])
        let feedID = try await store.followNew(original)
        try await enable(feedID, in: store)
        try await store.commitFeedRefresh(feedID: feedID, outcome: .modified(original, FeedResponseMetadata()), at: now, alertsAuthorized: true, notificationsEnabled: notifies(feedID))
        try await store.commitFeedRefresh(feedID: feedID, outcome: .modified(makeFeed(["old", "new"]), FeedResponseMetadata()), at: now.addingTimeInterval(3_600), alertsAuthorized: true, notificationsEnabled: notifies(feedID))
        let center = RecordingEpisodeCenter()
        center.holdAdds = true
        let notifications = EpisodeNotificationService(libraryStore: store, center: center, defaults: defaults)
        let addStarted = expectation(description: "OS add started")
        center.onAddStarted = { addStarted.fulfill() }
        let draining = Task { await notifications.deliverPending() }
        await fulfillment(of: [addStarted], timeout: 5)
        try await store.unfollow(feedID: feedID)
        let suppressing = Task { await notifications.suppressPending(for: feedID) }
        center.releaseAdd()
        await draining.value
        await suppressing.value
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertEqual(center.added.count, 1)
    }

    @MainActor
    func testTwoFeedsKeepOptInAndDiscoveryBaselinesIndependent() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let optedIn = makeFeed(["old"], name: "Opted in", path: "opted-in")
        let silent = makeFeed(["old"], name: "Silent", path: "silent")
        let optedInID = try await store.followNew(optedIn)
        let silentID = try await store.followNew(silent)
        let center = RecordingEpisodeCenter()
        let notifications = EpisodeNotificationService(libraryStore: store, center: center, defaults: defaults)
        try await enable(optedInID, in: store)
        for (feedID, feed) in [(optedInID, optedIn), (silentID, silent)] {
            try await store.commitFeedRefresh(
                feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()),
                at: now, alertsAuthorized: true, notificationsEnabled: notifies(feedID)
            )
        }
        try await store.commitFeedRefresh(
            feedID: optedInID,
            outcome: .modified(makeFeed(["old", "first"], name: "Opted in", path: "opted-in"), FeedResponseMetadata()),
            at: now.addingTimeInterval(3_600), alertsAuthorized: true, notificationsEnabled: notifies(optedInID)
        )
        try await store.commitFeedRefresh(
            feedID: silentID,
            outcome: .modified(makeFeed(["old", "first"], name: "Silent", path: "silent"), FeedResponseMetadata()),
            at: now.addingTimeInterval(3_600), alertsAuthorized: true, notificationsEnabled: notifies(silentID)
        )
        await notifications.deliverPending()
        XCTAssertEqual(center.added.map(\.content.title), ["Opted in"])
        try await enable(silentID, in: store)
        await notifications.deliverPending()
        XCTAssertEqual(center.added.count, 1)
        try await store.commitFeedRefresh(
            feedID: silentID,
            outcome: .modified(makeFeed(["old", "first"], name: "Silent", path: "silent"), FeedResponseMetadata()),
            at: now.addingTimeInterval(5_400), alertsAuthorized: true, notificationsEnabled: notifies(silentID)
        )
        try await store.commitFeedRefresh(
            feedID: silentID,
            outcome: .modified(makeFeed(["old", "first", "later"], name: "Silent", path: "silent"), FeedResponseMetadata()),
            at: now.addingTimeInterval(7_200), alertsAuthorized: true, notificationsEnabled: notifies(silentID)
        )
        await notifications.deliverPending()
        XCTAssertEqual(center.added.map(\.content.body), ["first", "later"])
        notifications.receive(userInfo: try XCTUnwrap(center.added.last).content.userInfo)
        XCTAssertEqual(notifications.pendingNavigation?.feedID, silentID)
    }

    @MainActor
    func testDeniedDiscoveryNeverBecomesAlertBacklogAfterPermissionGrant() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let original = makeFeed(["old"])
        let feedID = try await store.followNew(original)
        try await enable(feedID, in: store)
        try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(original, FeedResponseMetadata()),
            at: now, alertsAuthorized: false, notificationsEnabled: notifies(feedID)
        )
        try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(makeFeed(["old", "denied"]), FeedResponseMetadata()),
            at: now.addingTimeInterval(3_600), alertsAuthorized: false, notificationsEnabled: notifies(feedID)
        )
        let center = RecordingEpisodeCenter()
        let service = EpisodeNotificationService(libraryStore: store, center: center, defaults: defaults)
        await service.deliverPending()
        XCTAssertTrue(center.added.isEmpty)
        try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(makeFeed(["old", "denied", "allowed"]), FeedResponseMetadata()),
            at: now.addingTimeInterval(7_200), alertsAuthorized: true, notificationsEnabled: notifies(feedID)
        )
        await service.deliverPending()
        XCTAssertEqual(center.added.map(\.content.body), ["allowed"])
    }

    @MainActor
    func testPermissionPromptOnlyOnExplicitEnableWhenUndetermined() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feedID = try await store.followNew(makeFeed(["old"]))
        let center = RecordingEpisodeCenter()
        center.status = .notDetermined
        let service = EpisodeNotificationService(libraryStore: store, center: center, defaults: defaults)
        let initialStatus = await service.authorizationStatus()
        XCTAssertEqual(initialStatus, .notDetermined)
        XCTAssertEqual(center.authorizationRequests, 0)
        let result = try await service.setEnabled(true, for: feedID)
        XCTAssertEqual(result, .denied)
        XCTAssertEqual(center.authorizationRequests, 1)
        XCTAssertTrue(service.isEnabled(feedID))
        _ = try await service.setEnabled(true, for: feedID)
        XCTAssertEqual(center.authorizationRequests, 1)
    }

    private func makeFeed(_ ids: [String], name: String = "Example", path: String = "feed") -> Podcast {
        let url = URL(string: "https://example.com/\(path).xml")!
        return Podcast(
            requestedURL: url,
            effectiveURL: url, title: name,
            episodes: ids.map { guid in
                Episode(guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                        publicationDate: now.addingTimeInterval(guid == "old" ? -86_400 : 0))
            }
        )
    }
}

@MainActor
private final class RecordingEpisodeCenter: EpisodeNotificationCenter {
    var added: [UNNotificationRequest] = []
    var pending = Set<String>()
    var holdAdds = false
    var status: UNAuthorizationStatus = .authorized
    var authorizationRequests = 0
    var onAddStarted: (() -> Void)?
    private var addContinuation: CheckedContinuation<Void, Never>?

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization() async throws -> Bool {
        authorizationRequests += 1
        status = .denied
        return false
    }
    func pendingIdentifiers() async -> Set<String> { pending }
    func deliveredIdentifiers() async -> Set<String> { [] }
    func add(_ request: UNNotificationRequest) async throws {
        onAddStarted?()
        if holdAdds { await withCheckedContinuation { addContinuation = $0 } }
        added.append(request)
        pending.insert(request.identifier)
    }
    func releaseAdd() { addContinuation?.resume(); addContinuation = nil }
    func removePending(identifiers: [String]) { pending.subtract(identifiers) }
}
