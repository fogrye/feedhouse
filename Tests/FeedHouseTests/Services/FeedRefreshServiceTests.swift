import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

final class FeedRefreshServiceTests: XCTestCase {
    private var directory: URL!
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
    }

    @MainActor
    func testNoAccountConditionalRevalidationPersistsCheckAndHourlyEligibility() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        let feedID = try await store.followNew(feed)
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, validators, _ in
            await recorder.record(validators)
            let metadata = FeedResponseMetadata(etag: "version-1")
            return validators.etag == nil ? .modified(feed, metadata) : .notModified(metadata)
        })
        let first = await service.refreshDueFeeds()
        XCTAssertEqual(first.succeeded, 1)
        XCTAssertEqual(store.feedSchedules[feedID]?.lastCheckedAt, date)
        let second = await service.refreshDueFeeds()
        XCTAssertEqual(second.attempted, 0)
        let requestCount = await recorder.count
        XCTAssertEqual(requestCount, 1)
        let conditional = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(conditional.succeeded, 1)
        let etags = await recorder.etags
        XCTAssertEqual(etags, [nil, "version-1"])
        // A successful check of a feed without alerts waits an hour before the next one.
        let next = await service.nextEligibleDate()
        XCTAssertEqual(next, date.addingTimeInterval(3_600))
    }

    @MainActor
    func testRefreshWithoutPublicationDateKeepsTheKnownDate() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let published = Date(timeIntervalSince1970: 1_704_499_200)
        let dated = Episode(guid: "original", title: "original",
                            enclosureURL: URL(string: "https://example.com/original.mp3")!,
                            publicationDate: published)
        let feedID = try await store.followNew(podcast(episodes: [dated]))
        let undated = podcast(episodes: [episode("original")])
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            .modified(undated, FeedResponseMetadata())
        })
        let result = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(result.succeeded, 1)
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: feedID, guid: "original"))?.publicationDate, published)
    }

    @MainActor
    func testFailedFetchRetainsEpisodeAndDefersAttempt() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feedID = try await store.followNew(podcast(episodes: [episode("original")]))
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            .failure(.httpStatus(503), FeedResponseMetadata(retryAfter: date.addingTimeInterval(240)))
        })
        let first = await service.refreshDueFeeds()
        XCTAssertEqual(first.failed, 1)
        XCTAssertNotNil(store.episode(id: EpisodeID(feedID: feedID, guid: "original")))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.feedSchedules[feedID]?.nextAttemptAt), date.addingTimeInterval(240))
        let second = await service.refreshDueFeeds()
        XCTAssertEqual(second.attempted, 0)
    }

    @MainActor
    func testConcurrentDetailAndScheduledRefreshUseOneFetchForSameFeed() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        let feedID = try await store.followNew(feed)
        let gate = FeedFetchGate()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            await gate.fetchStarted()
            return .modified(feed, FeedResponseMetadata())
        })
        let detail = Task { await service.refresh(feedID: feedID, reason: .detail) }
        await gate.waitForStart()
        let scheduled = await service.refresh(feedID: feedID, reason: .scheduled)
        XCTAssertEqual(scheduled.attempted, 0)
        await gate.release()
        let completed = await detail.value
        let fetchCount = await gate.fetchCount
        XCTAssertEqual(completed.succeeded, 1)
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testTimeoutCommitsFailureAndDefersNextAutomaticAttempt() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feedID = try await store.followNew(podcast(episodes: [episode("original")]))
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, requestTimeout: 0.01,
                                         fetch: { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return .notModified(FeedResponseMetadata())
        })
        let first = await service.refreshDueFeeds()
        XCTAssertEqual(first.failed, 1)
        XCTAssertEqual(first.attempted, 1)
        XCTAssertFalse(first.cancelled)
        XCTAssertGreaterThan(try XCTUnwrap(store.feedSchedules[feedID]?.nextAttemptAt), date)
        let second = await service.refreshDueFeeds()
        XCTAssertEqual(second.attempted, 0)
    }

    @MainActor
    func testDetailRefreshInterleavesWithLaterScheduledBatchWithoutDuplicateFetch() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let firstFeed = podcast(episodes: [episode("first")])
        let otherURL = URL(string: "https://example.com/other.xml")!
        let secondFeed = Podcast(requestedURL: otherURL, effectiveURL: otherURL,
                                 title: "Other", episodes: [episode("second")])
        _ = try await store.follow(firstFeed)
        _ = try await store.follow(secondFeed)
        let date = self.date
        let candidates = try await store.feedRefreshCandidates(now: date)
        XCTAssertEqual(candidates.count, 2)
        let firstURL = candidates[0].url
        let secondID = candidates[1].feedID
        let gate = FeedFetchGate()
        let recorder = FeedRequestRecorder()
        let service = FeedRefreshService(libraryStore: store, now: { date },
                                         isLowPowerMode: { true }, fetch: { url, validators, _ in
            await recorder.record(validators)
            if url == firstURL { await gate.fetchStarted() }
            return .notModified(FeedResponseMetadata())
        })
        let scheduled = Task { await service.refreshDueFeeds() }
        await gate.waitForStart()
        let detail = await service.refresh(feedID: secondID, reason: .detail)
        XCTAssertEqual(detail.succeeded, 1)
        await gate.release()
        _ = await scheduled.value
        let count = await recorder.count
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testRefreshAllFeedsChecksFeedsThatAreNotDue() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feeds = [podcast(slug: "one"), podcast(slug: "two")]
        for feed in feeds { _ = try await store.follow(feed) }
        let byURL = Dictionary(uniqueKeysWithValues: feeds.map { ($0.effectiveURL, $0) })
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return .modified(byURL[url]!, FeedResponseMetadata(etag: "v1"))
        })
        let scheduled = await service.refreshDueFeeds()
        XCTAssertEqual(scheduled.succeeded, 2)
        let notDue = await service.refreshDueFeeds()
        XCTAssertEqual(notDue.attempted, 0)
        let pulled = await service.refreshAllFeeds()
        XCTAssertEqual(pulled.succeeded, 2)
        let urls = await recorder.urls
        XCTAssertEqual(urls.count, 4)
        // The pull revalidates with what the first fetch stored.
        let etags = await recorder.etags
        XCTAssertEqual(etags, [nil, nil, "v1", "v1"])
    }

    @MainActor
    func testRefreshAllFeedsSkipsAFeedAnotherRefreshIsFetching() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        _ = try await store.follow(feed)
        let gate = FeedFetchGate()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            await gate.fetchStarted()
            return .modified(feed, FeedResponseMetadata())
        })
        let scheduled = Task { await service.refreshDueFeeds() }
        await gate.waitForStart()
        let pulled = await service.refreshAllFeeds()
        XCTAssertEqual(pulled.attempted, 0)
        await gate.release()
        let completed = await scheduled.value
        let fetchCount = await gate.fetchCount
        XCTAssertEqual(completed.succeeded, 1)
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testRefreshFeedNowFetchesOnlyThatFeedEvenWhenNotDue() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let target = podcast(slug: "target")
        let other = podcast(slug: "other")
        let targetID = try await store.followNew(target)
        _ = try await store.follow(other)
        let byURL = Dictionary(uniqueKeysWithValues: [target, other].map { ($0.effectiveURL, $0) })
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return .modified(byURL[url]!, FeedResponseMetadata(etag: "v1"))
        })
        _ = await service.refreshDueFeeds()
        await recorder.reset()
        let pulled = await service.refreshFeedNow(targetID)
        XCTAssertEqual(pulled.attempted, 1)
        let urls = await recorder.urls
        XCTAssertEqual(urls, [target.effectiveURL])
    }

    @MainActor
    func testNotModifiedResponseWritesNoEpisodesAndKeepsValidators() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feed = podcast(episodes: (0..<40).map { episode("e\($0)") })
        let feedID = try await store.followNew(feed)
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, validators, _ in
            await recorder.record(validators)
            // A 304 that, as many servers do, repeats none of the validators.
            return validators.etag == nil
                ? .modified(feed, FeedResponseMetadata(etag: "v1", lastModified: "Mon, 01 Jan 2024 00:00:00 GMT"))
                : .notModified(FeedResponseMetadata())
        })
        _ = await service.refreshFeedNow(feedID)
        await store.resetWork()
        let second = await service.refreshFeedNow(feedID)
        let third = await service.refreshFeedNow(feedID)
        XCTAssertEqual(second.succeeded, 1)
        XCTAssertEqual(third.succeeded, 1)
        let work = await store.work()
        XCTAssertEqual(work.savedEpisodeRows, 0)
        XCTAssertEqual(work.snapshotRebuilds, 0)
        // Two refreshes, each touching only the podcast row (attempt, then check): never more than 4 saved models.
        XCTAssertLessThanOrEqual(work.savedModels, 4)
        let etags = await recorder.etags
        XCTAssertEqual(etags, [nil, "v1", "v1"])
        XCTAssertEqual(store.feedSchedules[feedID]?.lastCheckedAt, date)
    }

    /// Its original address is a web page, so it is never fetched; a later feed without the marker clears it.
    @MainActor
    func testAProviderShowNeverFallsBackToItsOriginalAddress() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let address = proxiedFeed(URL(string: "https://videos.example.com/channel/1")!)
        let feed = Podcast(requestedURL: address, effectiveURL: address, title: "Channel",
                           provider: "videos", episodes: [episode("original")])
        let feedID = try await store.followNew(feed)
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return .failure(.httpStatus(503), nil)
        })
        let result = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(result.failed, 1)
        let urls = await recorder.urls
        XCTAssertEqual(urls, [address])
        XCTAssertNotNil(store.episode(id: EpisodeID(feedID: feedID, guid: "original")))

        let unmarked = Podcast(requestedURL: address, effectiveURL: address, title: "Channel",
                               episodes: feed.episodes)
        let recovered = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            .modified(unmarked, FeedResponseMetadata())
        })
        _ = await recovered.refresh(feedID: feedID, reason: .manual)
        XCTAssertNil(store.podcast(feedID: feedID)?.provider)
    }

    /// Back on its web page, as a restored backup or another account leaves it.
    @MainActor
    func testAProviderShowWithoutAProxiedAddressIsNotFetched() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let address = proxiedFeed(URL(string: "https://videos.example.com/channel/1")!)
        let feedID = try await store.followNew(Podcast(
            requestedURL: address, effectiveURL: address, title: "Channel", provider: "videos",
            episodes: [episode("original")]
        ))
        let generation = UUID()
        let date = self.date
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!, username: "listener", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: date
        )
        let recorder = FeedRequestRecorder()
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return .failure(.httpStatus(404), nil)
        })
        let result = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(result.attempted, 0)
        let count = await recorder.count
        XCTAssertEqual(count, 0)
        let next = await service.nextEligibleDate()
        XCTAssertNil(next)
        XCTAssertNotNil(store.episode(id: EpisodeID(feedID: feedID, guid: "original")))
    }

    private func proxiedFeed(_ original: URL) -> URL {
        let encoded = Data(original.absoluteString.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "https://proxy.example.com/u/token/feed/\(encoded).xml")!
    }

    /// A podcast switched to the proxy's address, with the original feed still reachable.
    @MainActor
    private func proxiedStore() async throws -> (LibraryStore, FeedID, URL, URL) {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        let feedID = try await store.followNew(feed)
        let address = proxiedFeed(feed.effectiveURL)
        let generation = UUID()
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://proxy.example.com")!, username: "listener", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [address.absoluteString], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1), activeEpisodeID: nil, at: date
        )
        return (store, feedID, feed.effectiveURL, address)
    }

    @MainActor
    func testUnreachableProxyFallsBackToTheOriginalWithoutChangingTheStoredAddress() async throws {
        let (store, feedID, original, address) = try await proxiedStore()
        XCTAssertEqual(store.podcast(feedID: feedID)?.effectiveURL, address)
        let recorder = FeedRequestRecorder()
        let date = self.date
        let updated = podcast(episodes: [episode("original"), episode("fresh")])
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return url == original ? .modified(updated, FeedResponseMetadata(etag: "direct")) : .failure(.httpStatus(503))
        })
        let summary = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(summary.succeeded, 1)
        XCTAssertEqual(summary.failed, 0)
        let urls = await recorder.urls
        XCTAssertEqual(urls, [address, original])
        XCTAssertNotNil(store.episode(id: EpisodeID(feedID: feedID, guid: "fresh")))
        XCTAssertEqual(store.podcast(feedID: feedID)?.effectiveURL, address)
    }

    @MainActor
    func testFailureIsReportedOnlyWhenTheProxyAndTheOriginalBothFail() async throws {
        let (store, feedID, _, _) = try await proxiedStore()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, _, _ in
            .failure(.transport(.notConnectedToInternet))
        })
        let summary = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(summary.failed, 1)
    }

    @MainActor
    func testProxyAnswerOtherThanServerErrorDoesNotFallBack() async throws {
        let (store, feedID, _, address) = try await proxiedStore()
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { url, validators, _ in
            await recorder.record(validators, url: url)
            return .failure(.httpStatus(404))
        })
        let summary = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(summary.failed, 1)
        let urls = await recorder.urls
        XCTAssertEqual(urls, [address])
    }

    private func episode(_ guid: String) -> Episode {
        Episode(guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!)
    }

    private func podcast(episodes: [Episode]) -> Podcast {
        Podcast(requestedURL: URL(string: "https://example.com/feed.xml")!, effectiveURL: URL(string: "https://example.com/feed.xml")!, title: "Example", episodes: episodes)
    }

    private func podcast(slug: String) -> Podcast {
        let url = URL(string: "https://example.com/\(slug).xml")!
        return Podcast(requestedURL: url, effectiveURL: url, title: slug, episodes: [episode("\(slug)-1")])
    }
}

private actor FeedRequestRecorder {
    private(set) var etags: [String?] = []
    private(set) var urls: [URL] = []
    var count: Int { etags.count }
    func record(_ validators: FeedRequestValidators, url: URL? = nil) {
        etags.append(validators.etag)
        if let url { urls.append(url) }
    }
    func reset() { etags = []; urls = [] }
}

private actor FeedFetchGate {
    private(set) var fetchCount = 0
    private var started = false
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var fetchContinuation: CheckedContinuation<Void, Never>?

    func fetchStarted() async {
        fetchCount += 1
        started = true
        startContinuation?.resume()
        startContinuation = nil
        await withCheckedContinuation { fetchContinuation = $0 }
    }

    func waitForStart() async {
        if started { return }
        await withCheckedContinuation { startContinuation = $0 }
    }

    func release() {
        fetchContinuation?.resume()
        fetchContinuation = nil
    }
}
