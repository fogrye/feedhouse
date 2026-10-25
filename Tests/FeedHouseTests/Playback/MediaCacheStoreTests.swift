import Foundation
import XCTest
@testable import FeedHouse

final class MediaCacheStoreTests: XCTestCase {
    private var directory: URL!
    private var server: RangeServer!
    private var stores: [MediaCacheStore] = []

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        server = RangeServer()
        RangeServerProtocol.server = server
    }

    override func tearDown() {
        stores.forEach { $0.invalidate() }
        stores = []
        RangeServerProtocol.server = nil
        super.tearDown()
    }

    func testPlayingFetchesTheWholeEpisodeAndResumesAfterACutShortResponse() async throws {
        let audio = Self.bytes(1_000)
        let episode = server.host(audio, named: "a.mp3", endsEarlyAfter: 300)
        let store = makeStore()

        store.update(MediaCachePlan(current: episode, isPlaying: true))

        try await waitUntilComplete(episode, in: store)
        XCTAssertEqual(server.requests.map(\.range), ["bytes=0-", "bytes=300-999"])
        XCTAssertEqual(try cachedData(for: episode), audio)
    }

    func testServerWithoutRangesStillCachesTheWholeEpisode() async throws {
        let audio = Self.bytes(500)
        let episode = server.host(audio, named: "a.mp3", supportsRanges: false)
        let store = makeStore()

        store.update(MediaCachePlan(current: episode, isPlaying: true))

        try await waitUntilComplete(episode, in: store)
        XCTAssertEqual(try cachedData(for: episode), audio)
    }

    func testPreloadsTheStartOfEachUpcomingEpisodeBeforeEitherInFull() async throws {
        let current = server.host(Self.bytes(100), named: "current.mp3")
        let next = server.host(Self.bytes(100, seed: 1), named: "next.mp3")
        let afterNext = server.host(Self.bytes(100, seed: 2), named: "after.mp3")
        let store = makeStore(headBytes: 10)

        store.update(MediaCachePlan(current: current, upcoming: [next, afterNext], isPlaying: true))

        try await waitUntilComplete(afterNext, in: store)
        XCTAssertEqual(server.requests.map { "\($0.name) \($0.range)" }, [
            "current.mp3 bytes=0-",
            "next.mp3 bytes=0-9",
            "after.mp3 bytes=0-9",
            "next.mp3 bytes=10-99",
            "after.mp3 bytes=10-99",
        ])
        XCTAssertEqual(try cachedData(for: next), Self.bytes(100, seed: 1))
        XCTAssertEqual(try cachedData(for: afterNext), Self.bytes(100, seed: 2))
    }

    func testRestoredPausedEpisodeWaitsForPlayThenKeepsFetchingThroughAPause() async throws {
        let episode = server.host(Self.bytes(1_000), named: "a.mp3", endsEarlyAfter: 400)
        let store = makeStore()

        store.update(MediaCachePlan(current: episode, isPlaying: false))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.requests.count, 0)

        store.update(MediaCachePlan(current: episode, isPlaying: true))
        store.update(MediaCachePlan(current: episode, isPlaying: false))

        try await waitUntilComplete(episode, in: store)
        XCTAssertEqual(server.requests.count, 2)
    }

    func testEvictsTheLeastRecentlyPlayedEpisodesPastTheLimitButNeverPlannedOnes() async throws {
        let episodes = (0..<4).map { server.host(Self.bytes(100, seed: $0), named: "\($0).mp3") }
        let store = makeStore(limit: 250)

        for episode in episodes {
            store.update(MediaCachePlan(current: episode, isPlaying: true))
            try await waitUntilComplete(episode, in: store)
        }

        let remaining = await statuses(episodes, in: store)
        XCTAssertEqual(remaining.map { $0?.isComplete ?? false }, [false, false, true, true])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataURL(for: episodes[0]).path))
    }

    func testUpcomingEpisodePastTheLimitIsNotFetchedAhead() async throws {
        let current = server.host(Self.bytes(100), named: "current.mp3")
        let next = server.host(Self.bytes(200, seed: 1), named: "next.mp3")
        let store = makeStore(limit: 250, headBytes: 10)

        store.update(MediaCachePlan(current: current, upcoming: [next], isPlaying: true))

        try await waitUntilCached(10, of: next, in: store)
        try await Task.sleep(for: .milliseconds(300))
        let status = await store.status(for: next)
        XCTAssertEqual(status?.cachedBytes, 10)
        XCTAssertEqual(server.requests.map(\.range), ["bytes=0-", "bytes=0-9"])
    }

    func testClearWhilePlayingKeepsFillingThePlayingEpisodeButHoldsPreloads() async throws {
        let old = server.host(Self.bytes(100, seed: 1), named: "old.mp3")
        let current = server.host(Self.bytes(1_000), named: "current.mp3", endsEarlyAfter: 300)
        let next = server.host(Self.bytes(100, seed: 2), named: "next.mp3")
        let store = makeStore()
        store.update(MediaCachePlan(current: old, isPlaying: true))
        try await waitUntilComplete(old, in: store)

        // The rest of the playing episode is on its way when the listener clears the cache.
        server.holdRequests(to: current, after: 1)
        store.update(MediaCachePlan(current: current, upcoming: [next], isPlaying: true))
        try await waitUntilCached(300, of: current, in: store)
        try await waitFor { self.server.requests.filter { $0.name == "current.mp3" }.count == 2 }
        store.clear()
        _ = await store.status(for: current)
        server.releaseRequests()

        try await waitUntilComplete(current, in: store)
        XCTAssertEqual(try cachedData(for: current), Self.bytes(1_000))
        try await Task.sleep(for: .milliseconds(300))
        let afterClear = await statuses([old, next], in: store)
        XCTAssertEqual(afterClear.map { $0?.cachedBytes ?? 0 }, [0, 0])

        store.update(MediaCachePlan(current: next, isPlaying: true))
        try await waitUntilComplete(next, in: store)
    }

    func testEpisodeWithoutALengthIsLeftToStreamDirectlyInsteadOfRefetched() async throws {
        let episode = server.host(Self.bytes(500), named: "a.mp3", reportsTotal: false)
        let store = makeStore()

        store.update(MediaCachePlan(current: episode, isPlaying: true))
        try await waitFor { !self.server.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(server.requests.count, 1)
        let status = await store.status(for: episode)
        XCTAssertEqual(status?.cachedBytes, 0)
    }

    func testReopenedStoreServesWhatAnEarlierSessionCached() async throws {
        let audio = Self.bytes(300)
        let episode = server.host(audio, named: "a.mp3")
        let first = makeStore()
        first.update(MediaCachePlan(current: episode, isPlaying: true))
        try await waitUntilComplete(episode, in: first)
        first.invalidate()

        let reopened = makeStore()
        reopened.update(MediaCachePlan(current: episode, isPlaying: true))
        try await Task.sleep(for: .milliseconds(300))

        let status = await reopened.status(for: episode)
        XCTAssertEqual(status, MediaCacheStatus(cachedBytes: 300, contentLength: 300))
        XCTAssertEqual(server.requests.count, 1)
    }

    // MARK: Support

    private func makeStore(limit: Int64 = 1_000_000, headBytes: Int64 = 10) -> MediaCacheStore {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RangeServerProtocol.self]
        let store = MediaCacheStore(
            directory: directory, limit: limit, sessionConfiguration: configuration,
            headBytes: headBytes, freeBytes: { 100_000_000_000 }
        )
        stores.append(store)
        return store
    }

    private func waitUntilComplete(_ url: URL, in store: MediaCacheStore) async throws {
        try await waitUntil(url, in: store) { $0?.isComplete == true }
    }

    private func waitUntilCached(_ bytes: Int64, of url: URL, in store: MediaCacheStore) async throws {
        try await waitUntil(url, in: store) { ($0?.cachedBytes ?? 0) >= bytes }
    }

    private func waitUntil(
        _ url: URL, in store: MediaCacheStore, _ condition: (MediaCacheStatus?) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition(await store.status(for: url)) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for \(url.lastPathComponent); requests: \(server.requests)")
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out; requests: \(server.requests)")
    }

    private func statuses(_ urls: [URL], in store: MediaCacheStore) async -> [MediaCacheStatus?] {
        var result: [MediaCacheStatus?] = []
        for url in urls { result.append(await store.status(for: url)) }
        return result
    }

    private func dataURL(for url: URL) -> URL {
        directory.appendingPathComponent("\(MediaCacheStore.key(for: url)).media")
    }

    private func cachedData(for url: URL) throws -> Data {
        try Data(contentsOf: dataURL(for: url))
    }

    private static func bytes(_ count: Int, seed: Int = 0) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &* 7) })
    }
}

/// Serves hosted files over a stub URL protocol, honouring `Range` like a podcast host.
private final class RangeServer: @unchecked Sendable {
    struct File {
        let data: Data
        let supportsRanges: Bool
        let reportsTotal: Bool
        /// The first response ends cleanly after this many bytes, as when a host cuts a transfer short.
        var endsEarlyAfter: Int?
    }

    struct Request: CustomStringConvertible {
        let name: String
        let range: String
        var description: String { "\(name) \(range)" }
    }

    private let lock = NSLock()
    private var files: [URL: File] = [:]
    private var log: [Request] = []
    private var holds: [URL: Int] = [:]
    private var held: [() -> Void] = []
    private let host = "\(UUID().uuidString.lowercased()).example"

    var requests: [Request] { lock.withLock { log } }

    func host(
        _ data: Data, named name: String, supportsRanges: Bool = true, reportsTotal: Bool = true,
        endsEarlyAfter: Int? = nil
    ) -> URL {
        let url = URL(string: "https://\(host)/\(name)")!
        lock.withLock {
            files[url] = File(
                data: data, supportsRanges: supportsRanges, reportsTotal: reportsTotal, endsEarlyAfter: endsEarlyAfter
            )
        }
        return url
    }

    /// Requests to `url` after the first `count` get no answer until `releaseRequests()`.
    func holdRequests(to url: URL, after count: Int) {
        lock.withLock { holds[url] = count }
    }

    func releaseRequests() {
        let deliveries = lock.withLock {
            holds = [:]
            defer { held = [] }
            return held
        }
        deliveries.forEach { $0() }
    }

    func handle(_ request: URLRequest, deliver: @escaping (HTTPURLResponse, Data) -> Void) {
        let url = request.url!
        let (answer, isHeld): ((HTTPURLResponse, Data), Bool) = lock.withLock {
            let answer = respond(to: request)
            let earlier = log.filter { $0.name == url.lastPathComponent }.count - 1
            let isHeld = holds[url].map { earlier >= $0 } ?? false
            return (answer, isHeld)
        }
        if isHeld {
            lock.withLock { held.append { deliver(answer.0, answer.1) } }
        } else {
            deliver(answer.0, answer.1)
        }
    }

    /// Called with `lock` held.
    private func respond(to request: URLRequest) -> (HTTPURLResponse, Data) {
        let url = request.url!
        let range = request.value(forHTTPHeaderField: "Range") ?? ""
        log.append(Request(name: url.lastPathComponent, range: range))
        guard var file = files[url] else {
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let total = file.data.count
        var start = 0
        var end = total - 1
        var status = 200
        if file.supportsRanges, range.hasPrefix("bytes=") {
            let bounds = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            start = Int(bounds[0]) ?? 0
            end = bounds.count > 1 ? Int(bounds[1]).map { min($0, total - 1) } ?? total - 1 : total - 1
            status = 206
        }
        var body = file.data.subdata(in: start..<end + 1)
        if let cut = file.endsEarlyAfter {
            body = body.prefix(cut)
            file.endsEarlyAfter = nil
            files[url] = file
        }
        var headers = ["Content-Type": "audio/mpeg", "Content-Length": String(body.count)]
        if status == 206 {
            headers["Content-Range"] = "bytes \(start)-\(end)/\(file.reportsTotal ? String(total) : "*")"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (response, body)
    }
}

private final class RangeServerProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var server: RangeServer?

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let server = Self.server else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        server.handle(request) { [self] response, body in
            guard !lock.withLock({ stopped }) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // Delivered in pieces, as a network would.
            var offset = 0
            while offset < body.count {
                let next = min(offset + 64, body.count)
                client?.urlProtocol(self, didLoad: body.subdata(in: offset..<next))
                offset = next
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private let lock = NSLock()
    private var stopped = false

    override func stopLoading() {
        lock.withLock { stopped = true }
    }
}
