import Foundation
import UIKit
import XCTest
@testable import PodKnot

final class ArtworkStoreTests: XCTestCase {
    override func tearDown() {
        ArtworkURLProtocol.reset()
        super.tearDown()
    }

    @MainActor
    func testConcurrentSameArtworkFetchesOnceAndPublishesPreparedSnapshot() async {
        ArtworkURLProtocol.configure(data: Self.pngData, waitForRelease: true)
        let store = ArtworkStore(session: makeSession())
        let firstURL = URL(string: "https://artwork.test/cover.png#first")!
        let secondURL = URL(string: "https://artwork.test/cover.png#second")!

        let first = Task { await store.artwork(for: firstURL) }
        await ArtworkURLProtocol.waitForRequest()

        let second = Task { await store.artwork(for: secondURL) }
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
        let store = ArtworkStore(session: makeSession())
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
        let store = ArtworkStore(session: makeSession())
        let url = URL(string: "https://artwork.test/large.png")!

        let snapshot = await store.artwork(for: url)
        let first = try XCTUnwrap(snapshot.image?.cgImage)
        XCTAssertEqual(first.width, 512)
        XCTAssertEqual(first.height, 384)
        let second = await store.artwork(for: url)
        XCTAssertFalse(second.isFallback)
        XCTAssertEqual(ArtworkURLProtocol.requestCount, 1)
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
        let request = Self.state.beginRequest(for: self.request.url)
        if request.waitForRelease {
            _ = request.release.wait(timeout: .distantFuture)
        }

        guard let url = request.url, let data = request.data else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotLoadFromNetwork))
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: request.statusCode, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func configure(data: Data?, statusCode: Int = 200, waitForRelease: Bool = false) {
        state.configure(data: data, statusCode: statusCode, waitForRelease: waitForRelease)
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
}

private final class ArtworkURLProtocolState: @unchecked Sendable {
    struct Request {
        let url: URL?
        let data: Data?
        let statusCode: Int
        let waitForRelease: Bool
        let release: DispatchSemaphore
    }

    private let lock = NSLock()
    private var data: Data?
    private var statusCode = 200
    private var waitForRelease = false
    private var requestStartContinuation: CheckedContinuation<Void, Never>?
    private var release = DispatchSemaphore(value: 0)
    private var count = 0

    func configure(data: Data?, statusCode: Int, waitForRelease: Bool) {
        lock.withLock {
            self.data = data
            self.statusCode = statusCode
            self.waitForRelease = waitForRelease
            requestStartContinuation = nil
            release = DispatchSemaphore(value: 0)
            count = 0
        }
    }

    func reset() {
        configure(data: nil, statusCode: 200, waitForRelease: false)
    }

    func beginRequest(for url: URL?) -> Request {
        let (request, continuation) = lock.withLock { () -> (Request, CheckedContinuation<Void, Never>?) in
            count += 1
            let continuation = requestStartContinuation
            requestStartContinuation = nil
            return (
                Request(
                    url: url,
                    data: data,
                    statusCode: statusCode,
                    waitForRelease: waitForRelease,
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
