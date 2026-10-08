import Foundation
import XCTest
@testable import FeedHouse

/// Accepts every request and never answers, so a transfer a test starts stays in flight without touching the network.
final class OfflineURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

extension URLSessionConfiguration {
    /// Ephemeral, with every request answered by `OfflineURLProtocol`.
    static var offline: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineURLProtocol.self]
        return configuration
    }
}

extension XCTestCase {
    /// A session that never reaches the network, invalidated when the test ends.
    func makeOfflineSession() -> URLSession {
        let session = URLSession(configuration: .offline)
        addTeardownBlock { session.invalidateAndCancel() }
        return session
    }

    /// A download service whose transfers never reach the network unless `configuration` says otherwise;
    /// its session is invalidated when the test ends.
    @MainActor
    func makeDownloadService(
        library: LibraryStore, directory: URL, configuration: URLSessionConfiguration = .offline,
        freeBytes: @escaping @Sendable () -> Int64 = { 1_000_000 }
    ) throws -> DownloadService {
        let service = try DownloadService(
            library: library, directory: directory, sessionConfiguration: configuration, freeBytes: freeBytes
        )
        addTeardownBlock { @MainActor in service.invalidateSession() }
        return service
    }
}
