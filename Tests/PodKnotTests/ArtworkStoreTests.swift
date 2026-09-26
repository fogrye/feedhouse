import Foundation
import UIKit
import XCTest
@testable import PodKnot

final class ArtworkStoreTests: XCTestCase {
    private var directories: [URL] = []
    override func tearDown() {
        ArtworkURLProtocol.reset()
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
        super.tearDown()
    }

    @MainActor
    func testConcurrentSameArtworkFetchesOnceAndPublishesPreparedSnapshot() async {
        ArtworkURLProtocol.configure(data: Self.pngData, waitForRelease: true)
        let store = makeStore()
        let firstURL = URL(string: "https://artwork.test/cover.png#first")!
        let secondURL = URL(string: "https://artwork.test/cover.png#second")!

        let first = Task { await store.artwork(for: firstURL) }
        await ArtworkURLProtocol.waitForRequest()

        let second = Task { await store.artwork(for: secondURL, maxPixelSize: 100) }
        await Task.yield()
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)

        ArtworkURLProtocol.releaseResponse()
        let firstSnapshot = await first.value
        let secondSnapshot = await second.value

        XCTAssertFalse(firstSnapshot.isFallback)
        XCTAssertFalse(secondSnapshot.isFallback)
        XCTAssertNotNil(firstSnapshot.image)
        XCTAssertNotNil(secondSnapshot.image)
        XCTAssertEqual(firstSnapshot.palette, secondSnapshot.palette)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testMissingOrInvalidArtworkUsesSharedFallbackWithoutRefetching() async {
        ArtworkURLProtocol.configure(data: Data("not an image".utf8))
        let store = makeStore()
        let invalidURL = URL(string: "https://artwork.test/broken.png")!

        let firstFailure = await store.artwork(for: invalidURL)
        let secondFailure = await store.artwork(for: invalidURL)
        let missing = await store.artwork(for: nil)

        XCTAssertTrue(firstFailure.isFallback)
        XCTAssertTrue(secondFailure.isFallback)
        XCTAssertTrue(missing.isFallback)
        XCTAssertNil(firstFailure.image)
        XCTAssertEqual(firstFailure.palette, .fallback)
        XCTAssertEqual(secondFailure.palette, .fallback)
        XCTAssertEqual(missing.palette, .fallback)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testLargeArtworkIsDownsampledBeforeCaching() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(
            size: CGSize(width: 1_600, height: 1_200),
            format: format
        ).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_600, height: 1_200))
        }
        ArtworkURLProtocol.configure(data: data)
        let store = makeStore()
        let url = URL(string: "https://artwork.test/large.png")!

        let snapshot = await store.artwork(for: url)
        let first = try XCTUnwrap(snapshot.image?.cgImage)
        XCTAssertEqual(first.width, 512)
        XCTAssertEqual(first.height, 384)
        let second = await store.artwork(for: url)
        XCTAssertFalse(second.isFallback)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testArtworkSizesShareOneDownloadedSource() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(
            size: CGSize(width: 1_600, height: 1_200),
            format: format
        ).pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1_600, height: 1_200))
        }
        ArtworkURLProtocol.configure(data: data)
        let store = makeStore()
        let url = URL(string: "https://artwork.test/sized.png")!

        let rowSnapshot = await store.artwork(for: url, maxPixelSize: 100)
        let row = try XCTUnwrap(rowSnapshot.image?.cgImage)
        XCTAssertEqual(row.width, 128)
        XCTAssertEqual(row.height, 96)

        let detailSnapshot = await store.artwork(for: url, maxPixelSize: 400)
        let detail = try XCTUnwrap(detailSnapshot.image?.cgImage)
        XCTAssertEqual(detail.width, 512)
        XCTAssertEqual(detail.height, 384)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testClearingArtworkRemovesDiskAndRequiresRefetch() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData)
        let store = makeStore()
        let url = URL(string: "https://artwork.test/eviction.png")!

        _ = await store.artwork(for: url)
        try await store.clearCache()
        let bytes = try await store.diskUsage()
        XCTAssertEqual(bytes, 0)
        _ = await store.artwork(for: url)

        XCTAssertEqual(ArtworkURLProtocol.requestCount, 2)
    }

    @MainActor
    func testRestartUsesDiskWithoutNetwork() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData)
        let directory = makeDirectory()
        let url = URL(string: "https://artwork.test/restart.png")!
        let first = ArtworkStore(session: makeSession(), diskCache: ArtworkDiskCache(directory: directory))
        _ = await first.artwork(for: url)
        let restarted = ArtworkStore(session: makeSession(), diskCache: ArtworkDiskCache(directory: directory))
        let snapshot = await restarted.artwork(for: url)
        XCTAssertFalse(snapshot.isFallback)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testStaleArtworkRevalidatesWithBothValidatorsAnd304RetainsImage() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData, headers: [
            "Cache-Control": "max-age=0", "ETag": "\"cover-v1\"",
            "Last-Modified": "Wed, 23 Sep 2026 12:00:00 GMT"
        ])
        let store = makeStore()
        let url = URL(string: "https://artwork.test/revalidate.png")!
        _ = await store.artwork(for: url)
        ArtworkURLProtocol.configure(data: Data(), statusCode: 304, headers: ["Cache-Control": "max-age=3600"])
        var snapshots: [ArtworkSnapshot] = []
        for await snapshot in store.updates(for: url) { snapshots.append(snapshot) }
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertTrue(snapshots.allSatisfy { !$0.isFallback })
        XCTAssertEqual(ArtworkURLProtocol.lastRequest?.value(forHTTPHeaderField: "If-None-Match"), "\"cover-v1\"")
        XCTAssertEqual(ArtworkURLProtocol.lastRequest?.value(forHTTPHeaderField: "If-Modified-Since"), "Wed, 23 Sep 2026 12:00:00 GMT")
        _ = await store.artwork(for: url)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func testNoStoreArtworkIsNotRetainedInMemoryOrDisk() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData, headers: ["Cache-Control": "no-store"])
        let store = makeStore()
        let url = URL(string: "https://artwork.test/private.png")!
        let image = await store.artwork(for: url)
        XCTAssertFalse(image.isFallback)
        let bytes = try await store.diskUsage()
        XCTAssertEqual(bytes, 0)
        _ = await store.artwork(for: url)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 2)
    }

    @MainActor
    func testFailedRevalidationKeepsStaleArtwork() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData, headers: ["Cache-Control": "no-cache"])
        let store = makeStore()
        let url = URL(string: "https://artwork.test/offline.png")!
        let original = await store.artwork(for: url)
        ArtworkURLProtocol.configure(data: Data(), statusCode: 503)
        var snapshots: [ArtworkSnapshot] = []
        for await snapshot in store.updates(for: url) { snapshots.append(snapshot) }
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertTrue(snapshots.allSatisfy { !$0.isFallback && $0.palette == original.palette })
    }

    @MainActor
    func testChangedImageRefreshesVisibleSnapshotAndSurvivesRestart() async throws {
        let directory = makeDirectory()
        ArtworkURLProtocol.configure(data: Self.pngData, headers: ["Cache-Control": "max-age=0"])
        let store = ArtworkStore(session: makeSession(), diskCache: ArtworkDiskCache(directory: directory))
        let url = URL(string: "https://artwork.test/replaced.png")!
        let old = await store.artwork(for: url)
        let red = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        ArtworkURLProtocol.configure(data: red, headers: ["Cache-Control": "max-age=3600"])
        var snapshots: [ArtworkSnapshot] = []
        for await snapshot in store.updates(for: url) { snapshots.append(snapshot) }
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots.first?.palette, old.palette)
        XCTAssertNotEqual(snapshots.last?.palette, old.palette)
        let restarted = ArtworkStore(session: makeSession(), diskCache: ArtworkDiskCache(directory: directory))
        let persisted = await restarted.artwork(for: url)
        XCTAssertEqual(persisted.palette, snapshots.last?.palette)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    func test304WithoutFreshnessHeaderPreservesNoCacheDirective() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData, headers: ["Cache-Control": "no-cache", "ETag": "\"v1\""])
        let store = makeStore()
        let url = URL(string: "https://artwork.test/no-cache.png")!
        _ = await store.artwork(for: url)
        ArtworkURLProtocol.configure(data: Data(), statusCode: 304)
        for await _ in store.updates(for: url) {}
        for await _ in store.updates(for: url) {}
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 2)
    }

    @MainActor
    func testClearDuringDownloadCannotRepopulateCache() async throws {
        ArtworkURLProtocol.configure(data: Self.pngData, waitForRelease: true)
        let store = makeStore()
        let url = URL(string: "https://artwork.test/clear-race.png")!
        let loading = Task { await store.artwork(for: url) }
        await ArtworkURLProtocol.waitForRequest()
        try await store.clearCache()
        ArtworkURLProtocol.releaseResponse()
        _ = await loading.value
        let bytes = try await store.diskUsage()
        XCTAssertEqual(bytes, 0)
        ArtworkURLProtocol.configure(data: Self.pngData)
        let next = await store.artwork(for: url)
        XCTAssertFalse(next.isFallback)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
    }

    @MainActor
    private func makeStore() -> ArtworkStore {
        ArtworkStore(session: makeSession(), diskCache: ArtworkDiskCache(directory: makeDirectory()))
    }

    private func makeDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directories.append(url)
        return url
    }

    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArtworkURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @MainActor private static let pngData = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).pngData { context in
        UIColor.systemBlue.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

private final class ArtworkURLProtocol: URLProtocol {
    private static let state = ArtworkURLProtocolState()

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "artwork.test"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = Self.state.beginRequest(for: self.request)
        if request.waitForRelease {
            _ = request.release.wait(timeout: .distantFuture)
        }

        guard let url = request.url, let data = request.data else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotLoadFromNetwork))
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: request.statusCode, httpVersion: nil, headerFields: request.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func configure(data: Data?, statusCode: Int = 200, waitForRelease: Bool = false, headers: [String: String] = [:]) {
        state.configure(data: data, statusCode: statusCode, waitForRelease: waitForRelease, headers: headers)
    }

    static func reset() {
        state.reset()
    }

    static func waitForRequest() async {
        await state.waitForRequest()
    }

    static func releaseResponse() {
        state.releaseResponse()
    }

    static var requestCount: Int {
        state.requestCount
    }

    static var lastRequest: URLRequest? { state.lastRequest }
}

private final class ArtworkURLProtocolState: @unchecked Sendable {
    struct Request {
        let url: URL?
        let data: Data?
        let statusCode: Int
        let waitForRelease: Bool
        let headers: [String: String]
        let release: DispatchSemaphore
    }

    private let lock = NSLock()
    private var data: Data?
    private var statusCode = 200
    private var waitForRelease = false
    private var requestStartContinuation: CheckedContinuation<Void, Never>?
    private var release = DispatchSemaphore(value: 0)
    private var count = 0
    private var headers: [String: String] = [:]
    private var latestRequest: URLRequest?
    var lastRequest: URLRequest? { lock.withLock { latestRequest } }

    func configure(data: Data?, statusCode: Int, waitForRelease: Bool, headers: [String: String] = [:]) {
        lock.withLock {
            self.data = data
            self.statusCode = statusCode
            self.waitForRelease = waitForRelease
            requestStartContinuation = nil
            release = DispatchSemaphore(value: 0)
            count = 0
            self.headers = headers
            latestRequest = nil
        }
    }

    func reset() {
        configure(data: nil, statusCode: 200, waitForRelease: false)
    }

    func beginRequest(for urlRequest: URLRequest) -> Request {
        let (request, continuation) = lock.withLock { () -> (Request, CheckedContinuation<Void, Never>?) in
            count += 1
            latestRequest = urlRequest
            let continuation = requestStartContinuation
            requestStartContinuation = nil
            return (
                Request(
                    url: urlRequest.url,
                    data: data,
                    statusCode: statusCode,
                    waitForRelease: waitForRelease,
                    headers: headers,
                    release: release
                ),
                continuation
            )
        }
        continuation?.resume()
        return request
    }

    func waitForRequest() async {
        await withCheckedContinuation { continuation in
            let requestAlreadyStarted = lock.withLock {
                guard count == 0 else { return true }
                requestStartContinuation = continuation
                return false
            }
            if requestAlreadyStarted {
                continuation.resume()
            }
        }
    }

    func releaseResponse() {
        release.signal()
    }

    var requestCount: Int {
        lock.withLock { count }
    }
}
