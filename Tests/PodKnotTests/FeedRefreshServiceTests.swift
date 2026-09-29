import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

final class FeedRefreshServiceTests: XCTestCase {
    private var directory: URL!
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    func testNoAccountConditionalRevalidationPersistsCheckAndHourlyEligibility() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        guard case let .followed(feedID) = try await store.follow(feed) else {
            return XCTFail("Expected follow")
        }
        let recorder = FeedRequestRecorder()
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, validators, _ in
            await recorder.record(validators)
            let metadata = FeedResponseMetadata(etag: "version-1")
            return validators.etag == nil ? .modified(feed, metadata) : .notModified(metadata)
        })
        let first = await service.refreshDueFeeds()
        XCTAssertEqual(first.succeeded, 1)
        XCTAssertEqual(store.podcast(feedID: feedID)?.lastFeedCheckedAt, date)
        let second = await service.refreshDueFeeds()
        XCTAssertEqual(second.attempted, 0)
        let requestCount = await recorder.count
        XCTAssertEqual(requestCount, 1)
        let conditional = await service.refresh(feedID: feedID, reason: .manual)
        XCTAssertEqual(conditional.succeeded, 1)
        let etags = await recorder.etags
        XCTAssertEqual(etags, [nil, "version-1"])
        let next = await service.nextEligibleDate()
        XCTAssertNotNil(next)
        XCTAssertGreaterThan(next!, date)
    }

    @MainActor
    func testRefreshWithoutPublicationDateKeepsTheKnownDate() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let published = Date(timeIntervalSince1970: 1_704_499_200)
        let dated = Episode(guid: "original", title: "original",
                            enclosureURL: URL(string: "https://example.com/original.mp3")!,
                            publicationDate: published)
        guard case let .followed(feedID) = try await store.follow(podcast(episodes: [dated])) else {
            return XCTFail("Expected follow")
        }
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
        guard case let .followed(feedID) = try await store.follow(podcast(episodes: [episode("original")])) else {
            return XCTFail("Expected follow")
        }
        let date = self.date
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { _, _, _ in
            .failure(.httpStatus(503), FeedResponseMetadata(retryAfter: date.addingTimeInterval(240)))
        })
        let first = await service.refreshDueFeeds()
        XCTAssertEqual(first.failed, 1)
        XCTAssertNotNil(store.episode(id: EpisodeID(feedID: feedID, guid: "original")))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(store.podcast(feedID: feedID)?.nextFeedAttemptAt), date.addingTimeInterval(240))
        let second = await service.refreshDueFeeds()
        XCTAssertEqual(second.attempted, 0)
    }

    @MainActor
    func testConcurrentDetailAndScheduledRefreshUseOneFetchForSameFeed() async throws {
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("library.store"))
        let feed = podcast(episodes: [episode("original")])
        guard case let .followed(feedID) = try await store.follow(feed) else {
            return XCTFail("Expected follow")
        }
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
        guard case let .followed(feedID) = try await store.follow(podcast(episodes: [episode("original")])) else {
            return XCTFail("Expected follow")
        }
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
        XCTAssertGreaterThan(try XCTUnwrap(store.podcast(feedID: feedID)?.nextFeedAttemptAt), date)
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

    private func episode(_ guid: String) -> Episode {
        Episode(guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!)
    }

    private func podcast(episodes: [Episode]) -> Podcast {
        Podcast(requestedURL: URL(string: "https://example.com/feed.xml")!, effectiveURL: URL(string: "https://example.com/feed.xml")!, title: "Example", episodes: episodes)
    }
}

private actor FeedRequestRecorder {
    private(set) var etags: [String?] = []
    var count: Int { etags.count }
    func record(_ validators: FeedRequestValidators) { etags.append(validators.etag) }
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
