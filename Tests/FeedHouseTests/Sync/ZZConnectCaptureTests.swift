import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Throwaway probe: replays the three response bodies captured from a real gPodder-standard connect
/// (`/tmp/feedhouse-connect-capture/`) through the real client, the real `GPodderSyncService.connect` and the real
/// `LibraryStore.commitSyncBaseline`, one step per test, to show where the connect loop breaks.
@MainActor
final class ZZConnectCaptureTests: XCTestCase {
    private static let captureDirectory = "/tmp/feedhouse-connect-capture/"
    private static let fileNames = [
        "simple": "1-simple-subscriptions.json",
        "v2": "2-v2-subscriptions-since0.json",
        "episodes": "3-episodes-full.json"
    ]

    private var directory: URL!
    private var suiteName: String!
    private var secrets: InMemorySecrets!
    private var bodies: [String: Data] = [:]

    override func setUpWithError() throws {
        for name in Self.fileNames.values {
            try XCTSkipUnless(
                FileManager.default.fileExists(atPath: Self.captureDirectory + name),
                "Capture \(name) is not in \(Self.captureDirectory)"
            )
        }
        for (key, name) in Self.fileNames {
            bodies[key] = try Data(contentsOf: URL(fileURLWithPath: Self.captureDirectory + name))
        }
        directory = try makeTemporaryDirectory()
        suiteName = makeIsolatedDefaultsSuite()
        secrets = InMemorySecrets()
        ZZCaptureURLProtocol.state.configure(bodies)
    }

    override func tearDown() {
        ZZCaptureURLProtocol.state.configure([:])
    }

    // MARK: - Step 1: the real client decoders

    /// GET /subscriptions/alice.json through `pullCurrentSubscriptions` (decoder with requiresCursor false).
    func testStep1aSimpleSubscriptionsDecode() async throws {
        let expected = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodies["simple"]!) as? [Any]).count
        let result = try await makeClient().pullCurrentSubscriptions()
        print("ZZ step1a: simple subscriptions add=\(result.add.count) (body has \(expected)) timestamp=\(result.timestamp)")
        XCTAssertEqual(result.add.count, expected, "Duplicates or removed entries would change the count")
        XCTAssertTrue(result.remove.isEmpty)
    }

    /// GET /api/2/subscriptions/alice/{device}.json?since=0 through `pullSubscriptions` (requiresCursor true).
    func testStep1bV2SubscriptionDeltaDecodes() async throws {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodies["v2"]!) as? [String: Any])
        let result = try await makeClient().pullSubscriptions(since: 0)
        print("ZZ step1b: v2 delta add=\(result.add.count) remove=\(result.remove.count) timestamp=\(result.timestamp) "
            + "(body add=\((object["add"] as? [Any])?.count ?? -1) remove=\((object["remove"] as? [Any])?.count ?? -1) "
            + "timestamp=\(String(describing: object["timestamp"])))")
        XCTAssertEqual(result.add.count, (object["add"] as? [Any])?.count)
        XCTAssertEqual(result.remove.count, (object["remove"] as? [Any])?.count ?? 0)
    }

    /// GET /api/2/episodes/alice.json (no since) through `pullEpisodeActions(.full)` (requiresCursor false).
    func testStep1cFullEpisodeActionsDecode() async throws {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodies["episodes"]!) as? [String: Any])
        let expected = try XCTUnwrap(object["actions"] as? [Any]).count
        let result = try await makeClient().pullEpisodeActions(query: .full)
        let emptyEpisodes = result.actions.filter { $0.episode.isEmpty }.count
        print("ZZ step1c: actions=\(result.actions.count) (body has \(expected)) serverTimestamp=\(String(describing: result.serverTimestamp)) "
            + "emptyEpisode=\(emptyEpisodes) nilTimestamps=\(result.actions.filter { $0.timestamp == nil }.count)")
        XCTAssertEqual(result.actions.count, expected)
        XCTAssertNotNil(result.serverTimestamp)
    }

    // MARK: - Step 2: the real connect

    /// `connect` against the captured sequence with a library that already follows a few podcasts under their
    /// original (non-proxied) URLs, as a listener migrating to the proxy would have.
    @MainActor
    func testStep2aConnectWithOriginalURLsAlreadyFollowed() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let seeded = try await seedOriginalPodcasts(library, count: 3)
        print("ZZ step2a: seeded \(seeded.count) podcasts: \(seeded.map(\.absoluteString))")
        let service = makeService(library)

        await service.connect(serverURL: URL(string: "https://sync.example.com")!, username: "alice", secret: "secret")

        try await report(service: service, library: library, label: "step2a")
    }

    /// The same connect against an empty library, to tell a library-state problem from a transport problem.
    @MainActor
    func testStep2bConnectWithEmptyLibrary() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let service = makeService(library)

        await service.connect(serverURL: URL(string: "https://sync.example.com")!, username: "alice", secret: "secret")

        try await report(service: service, library: library, label: "step2b")
    }

    // MARK: - Step 3: commitSyncBaseline alone

    /// The baseline with the three real results (merged as `connect` does) into a library holding original URLs.
    @MainActor
    func testStep3aBaselineWithRealResultsIntoSeededLibrary() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        _ = try await seedOriginalPodcasts(library, count: 3)
        let (subscriptions, actions) = try await pulledResults()
        await commitBaseline(library, subscriptions: subscriptions, actions: actions, label: "step3a")
    }

    /// The same baseline into an empty library.
    @MainActor
    func testStep3bBaselineWithRealResultsIntoEmptyLibrary() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let (subscriptions, actions) = try await pulledResults()
        await commitBaseline(library, subscriptions: subscriptions, actions: actions, label: "step3b")
    }

    /// Real subscriptions, no actions: isolates the subscription half of the baseline.
    @MainActor
    func testStep3cBaselineSubscriptionsOnly() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let (subscriptions, actions) = try await pulledResults()
        await commitBaseline(
            library, subscriptions: subscriptions,
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: actions.serverTimestamp),
            label: "step3c"
        )
    }

    /// Real actions, no subscriptions: isolates the action half of the baseline (actions for feeds nobody follows).
    @MainActor
    func testStep3dBaselineActionsOnly() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let (subscriptions, actions) = try await pulledResults()
        await commitBaseline(
            library, subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: subscriptions.timestamp),
            actions: actions, label: "step3d"
        )
    }

    // MARK: - Helpers

    private var serverURL: URL { URL(string: "https://sync.example.com")! }

    private func makeClient() -> GPodderClient {
        GPodderClient(
            configuration: GPodderConfiguration(serverURL: serverURL, username: "alice", deviceID: "phone"),
            password: "secret", session: ZZCaptureURLProtocol.makeSession()
        )
    }

    @MainActor
    private func makeService(_ library: LibraryStore) -> GPodderSyncService {
        GPodderSyncService(
            libraryStore: library,
            playbackController: PlaybackController(library: library, engine: ManualPlaybackEngine()),
            stateStore: GPodderStateStore(defaultsSuiteName: suiteName, secrets: secrets, directory: directory),
            transportFactory: { configuration, secret, persisted in
                GPodderClient(
                    configuration: configuration, password: secret,
                    session: ZZCaptureURLProtocol.makeSession(), persistedCapabilities: persisted
                )
            }
        )
    }

    /// What `connect` pulls, merged the way `GPodderSyncService.merge` does (it is private there).
    private func pulledResults() async throws -> (GPodderSubscriptionPullResult, GPodderEpisodeActionPullResult) {
        let client = makeClient()
        _ = try await client.testConnection()
        let current = try await client.pullCurrentSubscriptions()
        let delta = try await client.pullSubscriptions(since: 0)
        var urls = Set(current.add)
        urls.formUnion(delta.add)
        urls.subtract(delta.remove)
        let subscriptions = GPodderSubscriptionPullResult(add: urls.sorted(), remove: [], timestamp: delta.timestamp)
        let actions = try await client.pullEpisodeActions(query: .full)
        print("ZZ pulled: subscriptions=\(subscriptions.add.count) ts=\(subscriptions.timestamp) "
            + "actions=\(actions.actions.count) ts=\(String(describing: actions.serverTimestamp))")
        return (subscriptions, actions)
    }

    @MainActor
    private func commitBaseline(
        _ library: LibraryStore, subscriptions: GPodderSubscriptionPullResult,
        actions: GPodderEpisodeActionPullResult, label: String
    ) async {
        let generation = UUID()
        do {
            let account = try await library.commitSyncBaseline(
                configuration: GPodderConfiguration(serverURL: serverURL, username: "alice", deviceID: "phone"),
                generation: generation, credentialKey: "account.\(generation.uuidString).secret",
                serverKindRaw: GPodderServerKind.standard.rawValue,
                actionCursorSupported: actions.serverTimestamp != nil,
                subscriptions: subscriptions, actions: actions, activeEpisodeID: nil, at: Date()
            )
            print("ZZ \(label): baseline ok. subscriptionCursor=\(account.subscriptionCursor) actionCursor=\(String(describing: account.actionCursor)) "
                + "podcasts=\(library.podcasts.count)")
        } catch {
            let message = "ZZ \(label): commitSyncBaseline threw \(type(of: error)): \(error) "
                + "| localized: \(error.localizedDescription) | reflecting: \(String(reflecting: error)) "
                + "| podcasts now: \(library.podcasts.count)"
            print(message)
            XCTFail(message)
        }
    }

    @MainActor
    private func report(service: GPodderSyncService, library: LibraryStore, label: String) async throws {
        let entries = ZZCaptureURLProtocol.state.entries
        let log = entries.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let account = try? await library.syncAccount()
        print("ZZ \(label): errorMessage=\(String(describing: service.errorMessage)) isConfigured=\(service.isConfigured) "
            + "account=\(account != nil) podcasts=\(library.podcasts.count) requests=\(entries.count)\n\(log)")
        if service.errorMessage != nil || !service.isConfigured || account == nil {
            XCTFail("""
            ZZ \(label): connect did not finish. errorMessage=\(String(describing: service.errorMessage)) \
            isConfigured=\(service.isConfigured) account=\(account != nil) podcasts=\(library.podcasts.count)
            Requests seen (\(entries.count)):
            \(log)
            """)
        }
        XCTAssertNil(service.errorMessage)
        XCTAssertTrue(service.isConfigured)
        XCTAssertNotNil(account)
    }

    /// Follows the first `count` captured podcasts under their original URLs (the proxied URLs' base64 segments),
    /// each with the episodes the captured actions mention so the baseline has something to match.
    @MainActor
    private func seedOriginalPodcasts(_ library: LibraryStore, count: Int) async throws -> [URL] {
        let proxied = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodies["simple"]!) as? [String])
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: bodies["episodes"]!) as? [String: Any])
        let actions = try XCTUnwrap(object["actions"] as? [[String: Any]])
        var originals: [URL] = []
        for proxiedURL in proxied.prefix(count) {
            let original = try XCTUnwrap(Self.originalURL(ofProxied: proxiedURL), "Cannot decode \(proxiedURL)")
            var seen = Set<String>()
            var episodes: [Episode] = []
            for action in actions where action["podcast"] as? String == proxiedURL {
                guard let guid = action["guid"] as? String, !guid.isEmpty, seen.insert(guid).inserted,
                      let enclosure = (action["episode"] as? String).flatMap(URL.init(string:)),
                      enclosure.scheme != nil else { continue }
                episodes.append(Episode(guid: guid, title: "Episode \(episodes.count + 1)", enclosureURL: enclosure,
                                        publicationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(episodes.count)),
                                        duration: 2_000))
                if episodes.count == 3 { break }
            }
            if episodes.isEmpty {
                episodes = [Episode(guid: "seed-\(originals.count)", title: "Seed",
                                    enclosureURL: URL(string: "https://example.com/seed-\(originals.count).mp3")!,
                                    duration: 100)]
            }
            _ = try await library.followNew(Podcast(
                requestedURL: original, effectiveURL: original, title: original.host ?? "Feed", episodes: episodes
            ))
            originals.append(original)
        }
        return originals
    }

    private static func originalURL(ofProxied proxied: String) -> URL? {
        guard let last = URL(string: proxied)?.lastPathComponent, last.hasSuffix(".xml") else { return nil }
        var encoded = String(last.dropLast(4)).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while encoded.count % 4 != 0 { encoded += "=" }
        return Data(base64Encoded: encoded).flatMap { String(data: $0, encoding: .utf8) }.flatMap(URL.init(string:))
    }
}

// MARK: - Stub server

private struct ZZLoggedRequest: CustomStringConvertible, Sendable {
    let method: String
    let path: String
    let query: String?
    let requestBytes: Int
    let status: Int
    let responseBytes: Int

    var description: String {
        "\(method) \(path)\(query.map { "?\($0)" } ?? "") [req \(requestBytes) B] -> \(status) [\(responseBytes) B]"
    }
}

private final class ZZCaptureState: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String: Data] = [:]
    private var log: [ZZLoggedRequest] = []

    func configure(_ bodies: [String: Data]) {
        lock.withLock {
            self.bodies = bodies
            log = []
        }
    }

    func body(_ key: String) -> Data { lock.withLock { bodies[key] ?? Data() } }
    func append(_ entry: ZZLoggedRequest) { lock.withLock { log.append(entry) } }
    var entries: [ZZLoggedRequest] { lock.withLock { log } }
}

private final class ZZCaptureURLProtocol: URLProtocol {
    static let state = ZZCaptureState()

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ZZCaptureURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "sync.example.com" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod ?? "GET"
        let (status, body, headers) = Self.respond(method: method, path: url.path, query: url.query)
        Self.state.append(ZZLoggedRequest(
            method: method, path: url.path, query: url.query,
            requestBytes: Self.bodySize(of: request), status: status, responseBytes: body.count
        ))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func respond(method: String, path: String, query: String?) -> (Int, Data, [String: String]) {
        let json = ["Content-Type": "application/json"]
        func ok(_ text: String) -> (Int, Data, [String: String]) { (200, Data(text.utf8), json) }
        let since = query?.split(separator: "&").compactMap { pair -> Int? in
            let parts = pair.split(separator: "=", maxSplits: 1)
            return parts.count == 2 && parts[0] == "since" ? Int(parts[1]) : nil
        }.first

        if path == "/index.php/apps/gpoddersync/subscriptions" { return (404, Data(), [:]) }
        if path == "/api/2/auth/alice/login.json" {
            return (200, Data(), ["Set-Cookie": "sessionid=x; Path=/"])
        }
        if path == "/api/2/auth/alice/logout.json" { return (200, Data(), [:]) }
        if path.hasPrefix("/api/2/devices/alice/") { return ok("{}") }
        if path == "/subscriptions/alice.json" { return (200, state.body("simple"), json) }
        if path.hasPrefix("/api/2/subscriptions/alice/"), path.hasSuffix(".json") {
            if method == "POST" { return ok(#"{"timestamp":1,"update_urls":[]}"#) }
            if since == 0 { return (200, state.body("v2"), json) }
            return ok(#"{"add":[],"remove":[],"timestamp":\#(since ?? 0)}"#)
        }
        if path == "/api/2/episodes/alice.json" {
            if method == "POST" { return ok(#"{"timestamp":1,"update_urls":[]}"#) }
            guard let since else { return (200, state.body("episodes"), json) }
            return ok(#"{"actions":[],"timestamp":\#(since)}"#)
        }
        return (404, Data(), [:])
    }

    private static func bodySize(of request: URLRequest) -> Int {
        if let body = request.httpBody { return body.count }
        guard let stream = request.httpBodyStream else { return 0 }
        stream.open()
        defer { stream.close() }
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { return total }
            total += count
        }
    }
}
