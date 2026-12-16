import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

private let chaptersURL = URL(string: "https://feeds.example.com/u/t/r/k/chapters.json")!
private let chaptersJSON = """
{"version":"1.2.0","chapters":[
  {"startTime":120,"title":"Second"},
  {"startTime":0,"title":"First"},
  {"startTime":90,"title":"Hidden","toc":false}
]}
"""
private let expectedChapters = [Chapter(title: "First", startTime: 0), Chapter(title: "Second", startTime: 120)]

/// Records the URL of every request and answers from a table.
private final class ChaptersStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [URL: (status: Int, body: Data)] = [:]
    nonisolated(unsafe) private static var urls: [URL] = []

    static var requested: [URL] { lock.withLock { urls } }

    static func reset() {
        lock.withLock {
            responses = [:]
            urls = []
        }
    }

    static func respond(to url: URL, status: Int = 200, body: String) {
        lock.withLock { responses[url] = (status, Data(body.utf8)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = Self.lock.withLock { () -> (status: Int, body: Data)? in
            Self.urls.append(url)
            return Self.responses[url]
        }
        guard let response, let http = HTTPURLResponse(
            url: url, statusCode: response.status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ChaptersStubProtocol.self]
    return URLSession(configuration: configuration)
}

private func storedEpisode(guid: String, chapters: URL?) -> StoredEpisode {
    StoredEpisode(
        id: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: guid),
        title: guid,
        author: nil,
        enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
        publicationDate: nil,
        duration: nil,
        artworkURL: nil,
        progress: 0,
        listening: ListeningState(passID: UUID()),
        controlRevision: 0,
        lastListenedAt: nil,
        download: nil,
        chaptersData: nil,
        chaptersURL: chapters
    )
}

final class ChaptersStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        ChaptersStubProtocol.reset()
    }

    @MainActor
    private func makeStore() -> ChaptersStore {
        ChaptersStore(session: stubSession(), directory: directory)
    }

    @MainActor
    func testAnEpisodeWithoutAChaptersURLHasNoChaptersAndAsksNothing() async {
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", chapters: nil)

        let chapters = await store.chapters(for: episode)

        XCTAssertTrue(chapters.isEmpty)
        XCTAssertNil(store.cachedChapters(for: episode))
        XCTAssertTrue(ChaptersStubProtocol.requested.isEmpty)
    }

    @MainActor
    func testChaptersAreFetchedOncePerRunWhateverTheContentType() async {
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", chapters: chaptersURL)
        XCTAssertNil(store.cachedChapters(for: episode))

        let first = await store.chapters(for: episode)
        let second = await store.chapters(for: episode)

        XCTAssertEqual(first, expectedChapters)
        XCTAssertEqual(second, first)
        XCTAssertEqual(store.cachedChapters(for: episode), first)
        XCTAssertEqual(ChaptersStubProtocol.requested, [chaptersURL])
    }

    @MainActor
    func testTheFetchedJSONIsKeptForTheNextRunAndUsedWhenTheNetworkFails() async {
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        let episode = storedEpisode(guid: "e0", chapters: chaptersURL)
        let fetched = await makeStore().chapters(for: episode)

        ChaptersStubProtocol.respond(to: chaptersURL, status: 503, body: "")
        let laterRun = makeStore()
        XCTAssertEqual(laterRun.cachedChapters(for: episode), fetched)
        let afterFailure = await laterRun.chapters(for: episode)
        XCTAssertEqual(afterFailure, fetched)
    }

    @MainActor
    func testAChangedURLIsFetchedAgain() async {
        let moved = URL(string: "https://feeds.example.com/u/t/r/k/chapters-v2.json")!
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        ChaptersStubProtocol.respond(to: moved, body: #"{"version":"1.2.0","chapters":[{"startTime":5,"title":"Only"}]}"#)
        let store = makeStore()
        _ = await store.chapters(for: storedEpisode(guid: "e0", chapters: chaptersURL))
        let newEpisode = storedEpisode(guid: "e0", chapters: moved)
        XCTAssertNil(store.cachedChapters(for: newEpisode))

        let chapters = await store.chapters(for: newEpisode)

        XCTAssertEqual(chapters, [Chapter(title: "Only", startTime: 5)])
        XCTAssertEqual(ChaptersStubProtocol.requested, [chaptersURL, moved])
    }

    @MainActor
    func testFailuresGiveNoChaptersAndAreTriedAgainNextTime() async {
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", chapters: chaptersURL)

        var chapters = await store.chapters(for: episode)
        XCTAssertTrue(chapters.isEmpty)
        ChaptersStubProtocol.respond(to: chaptersURL, status: 404, body: "{}")
        chapters = await store.chapters(for: episode)
        XCTAssertTrue(chapters.isEmpty)
        ChaptersStubProtocol.respond(to: chaptersURL, body: "<html>not json</html>")
        chapters = await store.chapters(for: episode)
        XCTAssertTrue(chapters.isEmpty)
        XCTAssertNil(store.cachedChapters(for: episode))

        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        chapters = await store.chapters(for: episode)
        XCTAssertEqual(chapters, expectedChapters)
        XCTAssertEqual(ChaptersStubProtocol.requested.count, 4)
    }
}

/// JSON chapters reach the player through the controller only when the feed has none inline.
final class ChaptersPlaybackWiringTests: XCTestCase {
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUpWithError() throws {
        defaults = try makeIsolatedDefaults()
        directory = try makeTemporaryDirectory()
        ChaptersStubProtocol.reset()
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
    }

    @MainActor
    private func makeEnvironment(inline: [Chapter]) async throws -> (PlaybackController, EpisodeID) {
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let feedID = try await library.followNew(Podcast(
            requestedURL: feedURL,
            effectiveURL: feedURL,
            title: "Show",
            episodes: [Episode(
                guid: "e0", title: "Episode", enclosureURL: URL(string: "https://example.com/e0.mp3")!,
                duration: 600, chapters: inline, chaptersURL: chaptersURL
            )]
        ))
        let store = ChaptersStore(session: stubSession(), directory: directory)
        let controller = PlaybackController(
            library: library, engine: ManualPlaybackEngine(), chaptersStore: store, defaults: defaults
        )
        return (controller, EpisodeID(feedID: feedID, guid: "e0"))
    }

    @MainActor
    func testJSONChaptersAppearOnceFetchedWhenTheFeedHasNoInlineOnes() async throws {
        let (controller, episode) = try await makeEnvironment(inline: [])

        controller.playEpisode(episode)

        XCTAssertEqual(controller.projection.prepared?.chapters, [])
        let deadline = Date().addingTimeInterval(3)
        while controller.projection.prepared?.chapters != expectedChapters, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(controller.projection.prepared?.chapters, expectedChapters)
    }

    @MainActor
    func testInlineChaptersAreKeptAndTheJSONIsNotFetched() async throws {
        let inline = [Chapter(title: "Inline", startTime: 0)]
        let (controller, episode) = try await makeEnvironment(inline: inline)

        controller.playEpisode(episode)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(controller.projection.prepared?.chapters, inline)
        XCTAssertTrue(ChaptersStubProtocol.requested.isEmpty)
    }
}

/// The current episode gets its JSON chapters without a play call: after a relaunch, and when a refresh adds the URL.
final class ChaptersCurrentEpisodeTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        defaults = try makeIsolatedDefaults()
        ChaptersStubProtocol.reset()
    }

    private func podcast(chapters: URL?) -> Podcast {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        return Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Show",
            episodes: [Episode(
                guid: "e0", title: "Episode", enclosureURL: URL(string: "https://example.com/e0.mp3")!,
                duration: 600, chaptersURL: chapters
            )]
        )
    }

    @MainActor
    private func waitForChapters(_ controller: PlaybackController) async throws {
        let deadline = Date().addingTimeInterval(3)
        while controller.projection.prepared?.chapters != expectedChapters, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    func testARestoredCurrentEpisodeLoadsItsJSONChaptersWithoutAPlayCall() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let library = try await LibraryStore.open(storeURL: storeURL)
        let feedID = try await library.followNew(podcast(chapters: chaptersURL))
        let episode = EpisodeID(feedID: feedID, guid: "e0")
        let first = PlaybackController(
            library: library, engine: ManualPlaybackEngine(),
            chaptersStore: ChaptersStore(session: stubSession(), directory: try makeTemporaryDirectory()),
            defaults: defaults
        )
        first.playEpisode(episode)
        first.pausePlayback()
        try await first.flushPersistence()

        ChaptersStubProtocol.reset()
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let restored = PlaybackController(
            library: reopened, engine: ManualPlaybackEngine(),
            chaptersStore: ChaptersStore(session: stubSession(), directory: try makeTemporaryDirectory()),
            defaults: defaults
        )

        XCTAssertEqual(restored.projection.playback.identity?.episodeID, episode)
        try await waitForChapters(restored)
        XCTAssertEqual(restored.projection.prepared?.chapters, expectedChapters)
    }

    @MainActor
    func testARefreshThatAddsTheChaptersURLToTheCurrentEpisodeLoadsThem() async throws {
        ChaptersStubProtocol.respond(to: chaptersURL, body: chaptersJSON)
        let library = try await LibraryStore.open(inMemory: true)
        let feedID = try await library.followNew(podcast(chapters: nil))
        let episode = EpisodeID(feedID: feedID, guid: "e0")
        let controller = PlaybackController(
            library: library, engine: ManualPlaybackEngine(),
            chaptersStore: ChaptersStore(session: stubSession(), directory: try makeTemporaryDirectory()),
            defaults: defaults
        )
        controller.playEpisode(episode)
        XCTAssertEqual(controller.projection.prepared?.chapters, [])

        _ = try await library.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcast(chapters: chaptersURL), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )

        try await waitForChapters(controller)
        XCTAssertEqual(controller.projection.prepared?.chapters, expectedChapters)
    }
}
