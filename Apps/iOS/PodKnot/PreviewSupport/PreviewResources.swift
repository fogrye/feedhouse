#if DEBUG
import Foundation
import PodKnotCore
import UserNotifications

private enum PreviewOfflineError: Error {
    case noNetwork
}

/// Intercepts every URLSession request, including user-initiated searches and refreshes.
final class PreviewOfflineURLProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class PreviewResources {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults

    init() throws {
        let name = UUID().uuidString
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PodKnotPreview-\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suiteName = "xyz.kuvshynov.PodKnot.Preview.\(name)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw CocoaError(.fileReadUnknown)
        }
        self.defaults = defaults
        defaults.set(AppTheme.petrol.rawValue, forKey: AppTheme.storageKey)
    }

    deinit {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    static func offlineSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewOfflineURLProtocol.self]
        return configuration
    }
}

final class PreviewSecrets: GPodderSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func value(for key: String) throws -> String? {
        lock.withLock { values[key] }
    }
    func set(_ value: String, for key: String) throws {
        lock.withLock { values[key] = value }
    }
    func removeValue(for key: String) throws {
        _ = lock.withLock { values.removeValue(forKey: key) }
    }
    func keys(withPrefix prefix: String) throws -> [String] {
        lock.withLock { values.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }
}

struct PreviewOfflineSyncTransport: GPodderTransport {
    func testConnection() async throws -> GPodderServerCapabilities { throw PreviewOfflineError.noNetwork }
    func pullCurrentSubscriptions() async throws -> GPodderSubscriptionPullResult { throw PreviewOfflineError.noNetwork }
    func pullSubscriptions(since _: Int) async throws -> GPodderSubscriptionPullResult { throw PreviewOfflineError.noNetwork }
    func pushSubscriptions(body _: Data) async throws -> GPodderSubscriptionPushResult { throw PreviewOfflineError.noNetwork }
    func pullEpisodeActions(query _: GPodderEpisodeActionQuery) async throws -> GPodderEpisodeActionPullResult {
        throw PreviewOfflineError.noNetwork
    }
    func pushEpisodeActions(body _: Data) async throws -> GPodderEpisodeActionPushResult {
        throw PreviewOfflineError.noNetwork
    }
}

@MainActor
final class PreviewNotificationCenter: EpisodeNotificationCenter {
    func authorizationStatus() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func pendingIdentifiers() async -> Set<String> { [] }
    func deliveredIdentifiers() async -> Set<String> { [] }
    func add(_: UNNotificationRequest) async throws {}
    func removePending(identifiers _: [String]) {}
}
#endif
