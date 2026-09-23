import Foundation
import XCTest
@testable import PodKnot
// swiftlint:disable file_length
// swiftlint:disable:next type_body_length
final class GPodderClientTests: XCTestCase {
    override func setUp() {
        GPodderURLProtocol.configure(.nextcloud)
    }
    override func tearDown() {
        GPodderURLProtocol.reset()
    }
    func testClientOwnedSessionDisablesSharedCookies() {
        let session = GPodderClient.makeSession()
        XCTAssertFalse(session.configuration.httpShouldSetCookies)
        XCTAssertFalse(session.configuration.httpCookieStorage === HTTPCookieStorage.shared)
    }

    func testClientOwnedSessionRejectsCrossOriginAndDowngradeRedirects() {
        let origin = URL(string: "https://sync.example.test/path")!
        XCTAssertTrue(GPodderClient.permitsRedirect(
            from: origin,
            to: URL(string: "https://sync.example.test/other")!
        ))
        XCTAssertFalse(GPodderClient.permitsRedirect(
            from: origin,
            to: URL(string: "https://other.example.test/path")!
        ))
        XCTAssertFalse(GPodderClient.permitsRedirect(
            from: origin,
            to: URL(string: "http://sync.example.test/path")!
        ))
    }

    func testSameOriginRedirectPreservesCredentialsAndRejectsLogin() throws {
        let sourceURL = URL(string: "https://sync.example.test/source")!
        var sourceRequest = URLRequest(url: sourceURL)
        sourceRequest.setValue("Basic credentials", forHTTPHeaderField: "Authorization")
        sourceRequest.setValue("session=value", forHTTPHeaderField: "Cookie")
        let response = try XCTUnwrap(HTTPURLResponse(
            url: sourceURL,
            statusCode: 302,
            httpVersion: nil,
            headerFields: nil
        ))
        let destination = URLRequest(url: URL(string: "https://sync.example.test/redirected")!)

        let redirected = try XCTUnwrap(GPodderClient.redirectedRequest(
            from: sourceRequest,
            response: response,
            to: destination
        ))

        XCTAssertEqual(redirected.value(forHTTPHeaderField: "Authorization"), "Basic credentials")
        XCTAssertEqual(redirected.value(forHTTPHeaderField: "Cookie"), "session=value")
        XCTAssertNil(GPodderClient.redirectedRequest(
            from: sourceRequest,
            response: response,
            to: URLRequest(url: URL(string: "https://sync.example.test/login")!)
        ))
    }

    func testConnectionRejectsNonLoopbackHTTPBeforeTraffic() async {
        do {
            try await makeClient(serverURL: URL(string: "http://sync.example.test")!).testConnection()
            XCTFail("Expected invalid server URL")
        } catch {
            XCTAssertEqual(error as? GPodderError, .invalidServerURL)
        }
        XCTAssertTrue(GPodderURLProtocol.requests.isEmpty)
    }

#if DEBUG
    func testConnectionAllowsLoopbackHTTPForTestServers() async throws {
        try await makeClient(serverURL: URL(string: "http://localhost")!).testConnection()
        XCTAssertEqual(GPodderURLProtocol.requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions"
        ])
    }
#endif

    func testCancelledRequestPreservesCancellation() async {
        GPodderURLProtocol.configure(.cancelled)
        do {
            try await makeClient().testConnection()
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
    }

    func testStandardGPodderSubscriptionPushUsesPOST() async throws {
        GPodderURLProtocol.configure(.gpodder)
        _ = try await makeClient().pushSubscriptions(
            add: ["https://example.com/added.xml"],
            remove: ["https://example.com/removed.xml"]
        )
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/api/2/auth/alice/login.json",
            "/api/2/devices/alice/phone.json",
            "/api/2/subscriptions/alice/phone.json"
        ])
        XCTAssertEqual(requests.map(\.method), ["GET", "POST", "POST", "POST"])
        let body = try XCTUnwrap(requests.last?.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String]])
        XCTAssertEqual(json["add"], ["https://example.com/added.xml"])
        XCTAssertEqual(json["remove"], ["https://example.com/removed.xml"])
    }
    func testStandardCurrentSubscriptionsUsesExactRoute() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let result = try await makeClient().pullCurrentSubscriptions()
        XCTAssertEqual(result.add, ["https://example.com/current.xml"])
        XCTAssertEqual(GPodderURLProtocol.requests.last?.path, "/subscriptions/alice.json")
        XCTAssertEqual(GPodderURLProtocol.requests.last?.method, "GET")
    }


    func testNextcloudSubscriptionSyncUsesNormalizedRoutesBodiesAndRewrites() async throws {
        let client = makeClient(serverURL: URL(string: "HTTPS://sync.example.test/nextcloud///?ignored=true#fragment")!)
        let pull = try await client.pullSubscriptions(since: 7)
        let push = try await client.pushSubscriptions(
            add: ["https://example.com/added.xml"],
            remove: ["https://example.com/removed.xml"]
        )
        XCTAssertEqual(pull, GPodderSubscriptionPullResult(
            add: ["https://example.com/added.xml"],
            remove: ["https://example.com/removed.xml"],
            timestamp: 42
        ))
        XCTAssertEqual(push.rewrites, [GPodderURLRewrite(
            oldURL: "https://old.example/feed.xml",
            newURL: "https://new.example/feed.xml"
        )])
        XCTAssertEqual(push.serverTimestamp, 43)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), [
            "/nextcloud/index.php/apps/gpoddersync/subscriptions",
            "/nextcloud/index.php/apps/gpoddersync/subscriptions",
            "/nextcloud/index.php/apps/gpoddersync/subscription_change/create"
        ])
        XCTAssertEqual(requests.map(\.query), ["since=0", "since=7", "deviceid=phone"])
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST"])
        XCTAssertTrue(requests.allSatisfy { $0.authorization?.hasPrefix("Basic ") == true })
        let body = try XCTUnwrap(requests.last?.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: [String]])
        XCTAssertEqual(json["add"], ["https://example.com/added.xml"])
        XCTAssertEqual(json["remove"], ["https://example.com/removed.xml"])
    }
    func testConnectionOnBareNextcloudOriginUsesAppEndpoint() async throws {
        try await makeClient().testConnection()
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), ["/index.php/apps/gpoddersync/subscriptions"])
        XCTAssertEqual(requests.map(\.query), ["since=0"])
    }
    func testConnectionWithExistingNextcloudAppRootAddsExactlyOneSuffix() async throws {
        let client = makeClient(serverURL: URL(string: "https://sync.example.test/deploy/index.php/apps/gpoddersync")!)
        try await client.testConnection()
        XCTAssertEqual(GPodderURLProtocol.requests.map(\.path), [
            "/deploy/index.php/apps/gpoddersync/subscriptions"
        ])
    }

    func testConnectionRejectsMalformedNextcloudProbe() async {
        GPodderURLProtocol.configure(.malformedProbe)
        do {
            try await makeClient().testConnection()
            XCTFail("Expected malformed response")
        } catch {
            XCTAssertEqual(error as? GPodderError, .malformedResponse)
        }
    }
    func testStandardGPodderFallbackLogsInAndRegistersDevice() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let client = makeClient()
        let pull = try await client.pullSubscriptions(since: 3)
        XCTAssertEqual(pull.add, ["https://example.com/standard.xml"])
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/api/2/auth/alice/login.json",
            "/api/2/devices/alice/phone.json",
            "/api/2/subscriptions/alice/phone.json"
        ])
        XCTAssertEqual(requests.map(\.query), ["since=0", nil, nil, "since=3"])
        XCTAssertTrue(requests[1].authorization?.hasPrefix("Basic ") == true)
        XCTAssertEqual(requests[2].cookie, "sessionid=test-session")
        XCTAssertEqual(requests[3].cookie, "sessionid=test-session")
    }
    func testStandardActionPullQueriesAggregatedAndPodcastFilter() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let client = makeClient()
        _ = try await client.pullEpisodeActions(query: .incremental(since: 9))
        _ = try await client.pullEpisodeActions(query: .podcast(url: "https://example.com/feed with space.xml", since: 11))
        let requests = GPodderURLProtocol.requests.filter { $0.path == "/api/2/episodes/alice.json" }
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems)
        let second = try XCTUnwrap(URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: first.map { ($0.name, $0.value) }), ["aggregated": "true", "since": "9"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: second.map { ($0.name, $0.value) }), ["aggregated": "true", "podcast": "https://example.com/feed with space.xml", "since": "11"])
        XCTAssertTrue(requests[1].url.absoluteString.contains("%20"))
    }
    func testRealServerActionWithoutIndividualTimestampUsesResponseTimestamp() async throws {
        GPodderURLProtocol.configure(.actionWithoutTimestamp)
        let result = try await makeClient().pullEpisodeActions(query: .full)
        XCTAssertEqual(result.serverTimestamp, 1_790_000_000)
        XCTAssertEqual(result.actions.map(\.timestamp), [1_790_000_000])
        XCTAssertEqual(result.actions.map(\.guid), ["atlas-002"])
    }

    func testUnsupportedAggregatedQueryFallsBackAndDisablesCapability() async throws {
        GPodderURLProtocol.configure(.unsupportedAggregated)
        let client = makeClient()

        _ = try await client.pullEpisodeActions(query: .incremental(since: 9))

        let requests = GPodderURLProtocol.requests.filter { $0.path == "/api/2/episodes/alice.json" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[0].query?.contains("aggregated=true") == true)
        XCTAssertEqual(
            URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems,
            [URLQueryItem(name: "since", value: "9")]
        )
        let capabilities = try await client.testConnection()
        XCTAssertFalse(capabilities.supportsAggregatedActions)
        XCTAssertTrue(capabilities.supportsPodcastActionFilter)
    }

    func testUnsupportedPodcastFilterFallsBackToGlobalIncremental() async throws {
        GPodderURLProtocol.configure(.unsupportedPodcast)
        let client = makeClient()

        _ = try await client.pullEpisodeActions(
            query: .podcast(url: "https://example.com/feed.xml", since: 11)
        )

        let requests = GPodderURLProtocol.requests.filter { $0.path == "/api/2/episodes/alice.json" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests[0].query?.contains("podcast=") == true)
        XCTAssertEqual(
            URLComponents(url: requests[1].url, resolvingAgainstBaseURL: false)?.queryItems,
            [URLQueryItem(name: "aggregated", value: "true"), URLQueryItem(name: "since", value: "11")]
        )
        let capabilities = try await client.testConnection()
        XCTAssertFalse(capabilities.supportsPodcastActionFilter)
    }

    func testActionQueryDoesNotFallbackOnAuthOrServerErrors() async throws {
        for (scenario, expectedError) in [
            (GPodderURLProtocolScenario.queryUnauthorized, GPodderError.authentication),
            (GPodderURLProtocolScenario.queryServerError, GPodderError.server(503))
        ] {
            GPodderURLProtocol.configure(scenario)
            let client = makeClient()
            do {
                _ = try await client.pullEpisodeActions(query: .incremental(since: 9))
                XCTFail("Expected \(expectedError)")
            } catch {
                XCTAssertEqual(error as? GPodderError, expectedError)
            }
            XCTAssertEqual(
                GPodderURLProtocol.requests.filter { $0.path == "/api/2/episodes/alice.json" }.count,
                1
            )
            let capabilities = try await client.testConnection()
            XCTAssertTrue(capabilities.supportsAggregatedActions)
        }
    }
    func testRetainedStandardClientReusesDetectionLoginRegistrationAndCookie() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let client = makeClient()
        _ = try await client.pullSubscriptions(since: 1)
        _ = try await client.pullEpisodeActions(query: .incremental(since: 2))
        _ = try await client.pullCurrentSubscriptions()
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.filter { $0.path == "/index.php/apps/gpoddersync/subscriptions" }.count, 1)
        XCTAssertEqual(requests.filter { $0.path == "/api/2/auth/alice/login.json" }.count, 1)
        XCTAssertEqual(requests.filter { $0.path == "/api/2/devices/alice/phone.json" }.count, 1)
        let authenticated = requests.dropFirst(1)
        XCTAssertTrue(authenticated.dropFirst(2).allSatisfy { $0.cookie == "sessionid=test-session" })
    }
    func testNextcloudPushesOnlyPlaybackActionsAndRejectsDownloads() async throws {
        GPodderURLProtocol.configure(.actions)
        let client = makeClient()
        let new = makeEpisodeAction(action: "new")
        let play = makeEpisodeAction(action: "play")
        let download = makeEpisodeAction(action: "download")
        let delete = makeEpisodeAction(action: "delete")
        let translatedNew = makeEpisodeAction(action: "play", position: 0)
        let initialPull = try await client.pullEpisodeActions(query: .incremental(since: 12))
        let push = try await client.pushEpisodeActions([new, play, download, delete])
        let roundTrip = try await client.pullEpisodeActions(query: .full)
        assertInitialActionPull(initialPull)
        XCTAssertEqual(push.serverTimestamp, 1_700_000_021)
        XCTAssertEqual(push.rewrites, [
            GPodderURLRewrite(oldURL: "https://old.example/feed.xml", newURL: "https://new.example/feed.xml")
        ])
        XCTAssertEqual(GPodderURLProtocol.uploadedActions, [translatedNew, play])
        XCTAssertEqual(roundTrip.actions, [translatedNew, play])
        XCTAssertEqual(roundTrip.serverTimestamp, 1_700_000_022)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/index.php/apps/gpoddersync/episode_action",
            "/index.php/apps/gpoddersync/episode_action/create",
            "/index.php/apps/gpoddersync/episode_action"
        ])
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "POST", "GET"])
        XCTAssertEqual(requests.map(\.query), ["since=0", "since=12", nil, "since=0"])
        XCTAssertEqual(requests[2].authorization, "Basic YWxpY2U6c2VjcmV0")
        let body = try XCTUnwrap(requests[2].body)
        let actions = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        XCTAssertEqual(actions.map { $0["action"] as? String }, ["play", "play"])
        XCTAssertEqual(actions.map { $0["position"] as? Int }, [0, 123])
    }
    func testNextcloudRejectsUnsupportedActionsWithoutPosting() async throws {
        GPodderURLProtocol.configure(.actions)
        let download = makeEpisodeAction(action: "download")
        let delete = makeEpisodeAction(action: "delete")
        let result = try await makeClient().pushEpisodeActions([download, delete])
        XCTAssertNil(result.serverTimestamp)
        XCTAssertFalse(GPodderURLProtocol.requests.contains { $0.method == "POST" })
    }
    func testStandardGPodderUploadsEveryActionWithPlaybackFieldsOnlyOnPlay() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let new = makeEpisodeAction(action: "new")
        let play = makeEpisodeAction(action: "play")
        let download = makeEpisodeAction(action: "download")
        let delete = makeEpisodeAction(action: "delete")
        let result = try await makeClient().pushEpisodeActions([new, play, download, delete])
        XCTAssertEqual(result.serverTimestamp, 1_700_000_021)
        let body = try XCTUnwrap(GPodderURLProtocol.requests.last?.body)
        let actions = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        XCTAssertEqual(actions.map { $0["action"] as? String }, ["new", "play", "download", "delete"])
        XCTAssertEqual(actions.map { $0["timestamp"] as? String }, Array(repeating: "2023-11-14T22:13:20Z", count: 4))
        for index in [0, 2, 3] {
            XCTAssertNil(actions[index]["position"])
            XCTAssertNil(actions[index]["started"])
            XCTAssertNil(actions[index]["total"])
        }
        XCTAssertEqual(actions[1]["position"] as? Int, 123)
        XCTAssertEqual(actions[1]["started"] as? Int, 0)
        XCTAssertEqual(actions[1]["total"] as? Int, 900)
    }
    func testAuthenticationServerAndMalformedResponsesAreMapped() async {
        await assertError(.authentication, scenario: .authentication)
        await assertError(.server(503), scenario: .server)
        await assertError(.malformedResponse, scenario: .malformed)
        await assertError(.rateLimited, scenario: .rateLimited)
        await assertError(.authentication, scenario: .loginRedirect)
    }
    private func makeEpisodeAction(action: String = "PLAY", position: Int = 123) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: "https://example.com/feed.xml", episode: "https://example.com/episode.mp3", guid: "guid",
            action: action, timestamp: 1_700_000_000, position: position, started: 0, total: 900, device: "phone"
        )
    }
    private func assertInitialActionPull(_ result: GPodderEpisodeActionPullResult) {
        XCTAssertEqual(result.actions.map(\.timestamp), [1_633_520_963, 1_700_000_010])
        XCTAssertEqual(result.actions.first?.action, "play")
        XCTAssertEqual(result.actions.first?.position, 900)
        XCTAssertEqual(result.serverTimestamp, 1_700_000_020)
    }
    private func assertError(_ expected: GPodderError, scenario: GPodderURLProtocolScenario) async {
        GPodderURLProtocol.configure(scenario)
        do {
            _ = try await makeClient().pullSubscriptions(since: 8)
            XCTFail("Expected \(expected)")
        } catch {
            XCTAssertEqual(error as? GPodderError, expected)
        }
    }
    private func makeClient(serverURL: URL = URL(string: "https://sync.example.test")!) -> GPodderClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GPodderURLProtocol.self]
        return GPodderClient(
            configuration: GPodderConfiguration(serverURL: serverURL, username: "alice", deviceID: "phone"),
            password: "secret",
            session: URLSession(configuration: configuration)
        )
    }
}
private enum GPodderURLProtocolScenario: Sendable {
    case nextcloud
    case gpodder
    case actionWithoutTimestamp
    case unsupportedAggregated
    case unsupportedPodcast
    case queryUnauthorized
    case queryServerError
    case actions
    case authentication
    case server
    case malformed
    case malformedProbe
    case cancelled
    case rateLimited
    case loginRedirect
}

private final class GPodderURLProtocol: URLProtocol {
    private static let state = GPodderURLProtocolState()

    override static func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return ["sync.example.test", "localhost"].contains(host)
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let scenario = Self.state.record(request, body: Self.body(from: request))
        if case .cancelled = scenario {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        let response = Self.response(for: scenario, request: request)
        let httpResponse = HTTPURLResponse(
            url: request.url!,
            statusCode: response.statusCode,
            httpVersion: nil,
            headerFields: response.headers
        )!
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func configure(_ scenario: GPodderURLProtocolScenario) { state.configure(scenario) }

    static func reset() { state.configure(.nextcloud) }

    private static func body(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return nil
        }
        stream.open()
        defer { stream.close() }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 {
                return nil
            }
            if count == 0 {
                return data
            }
            data.append(buffer, count: count)
        }
    }

    static var requests: [GPodderRecordedRequest] { state.requests }

    static var uploadedActions: [GPodderEpisodeAction] { state.uploadedActions }

    private static func response(
        for scenario: GPodderURLProtocolScenario,
        request: URLRequest
    ) -> GPodderURLProtocolResponse {
        let path = request.url?.path ?? ""
        let query = request.url?.query ?? ""

        switch scenario {
        case .nextcloud:
            return nextcloudResponse(for: path)
        case .actions:
            return actionResponse(for: path, query: query)
        case .gpodder:
            return gpodderResponse(for: path, method: request.httpMethod ?? "GET", query: query)
        case .actionWithoutTimestamp where path == "/api/2/episodes/alice.json":
            return .json("""
            {"actions":[{"podcast":"https://fixtures.podknot.example/atlas.xml",
            "episode":"https://fixtures.podknot.example/atlas-002.mp3",
            "guid":"atlas-002","action":"play","position":1400,"total":1400}],
            "timestamp":1790000000}
            """)
        case .unsupportedAggregated
            where path == "/api/2/episodes/alice.json" && query.contains("aggregated=true"):
            return .json(#"{"error":"Unsupported query parameter 'aggregated'"}"#, statusCode: 400)
        case .unsupportedPodcast
            where path == "/api/2/episodes/alice.json" && query.contains("podcast="):
            return .json(#"{"error":"Unknown query parameter 'podcast'"}"#, statusCode: 400)
        case .queryUnauthorized where path == "/api/2/episodes/alice.json":
            return .status(401)
        case .queryServerError where path == "/api/2/episodes/alice.json":
            return .status(503)
        case .actionWithoutTimestamp, .unsupportedAggregated, .unsupportedPodcast,
             .queryUnauthorized, .queryServerError:
            return gpodderResponse(for: path, method: request.httpMethod ?? "GET", query: query)
        case .authentication:
            return .status(401)
        case .server:
            return .status(503)
        case .malformed:
            return malformedResponse(for: path, query: query)
        case .malformedProbe:
            return .json("<html>Sign in</html>")
        case .rateLimited:
            return .status(429)
        case .loginRedirect:
            return GPodderURLProtocolResponse(statusCode: 302, body: Data(), headers: ["Location": "/login"])
        case .cancelled:
            return .status(500)
        }
    }

    private static func nextcloudResponse(for path: String) -> GPodderURLProtocolResponse {
        switch path {
        case "/index.php/apps/gpoddersync/subscriptions",
             "/nextcloud/index.php/apps/gpoddersync/subscriptions",
             "/deploy/index.php/apps/gpoddersync/subscriptions":
            return .json("{\"add\":[\"https://example.com/added.xml\"]," +
                "\"remove\":[\"https://example.com/removed.xml\"],\"timestamp\":42}")
        case "/nextcloud/index.php/apps/gpoddersync/subscription_change/create":
            return .json("{\"update_urls\":[[\"https://old.example/feed.xml\"," +
                "\"https://new.example/feed.xml\"]],\"timestamp\":43}")
        default:
            return .status(404)
        }
    }

    private static func gpodderResponse(for path: String, method: String, query: String) -> GPodderURLProtocolResponse {
        switch path {
        case "/index.php/apps/gpoddersync/subscriptions":
            return .status(404)
        case "/api/2/auth/alice/login.json":
            return GPodderURLProtocolResponse(statusCode: 200, body: Data(), headers: ["Set-Cookie": "sessionid=test-session; Path=/"])
        case "/api/2/devices/alice/phone.json":
            return .json("{}")
        case "/subscriptions/alice.json":
            return .json(#"["https://example.com/current.xml"]"#)
        case "/api/2/subscriptions/alice/phone.json":
            return .json(#"{"add":["https://example.com/standard.xml"],"remove":[],"timestamp":11}"#)
        case "/api/2/episodes/alice.json" where method == "GET":
            return .json(#"{"actions":[],"timestamp":17}"#)
        case "/api/2/episodes/alice.json":
            return .json("{\"timestamp\":1700000021}")
        default:
            return .status(404)
        }
    }

    private static func actionResponse(for path: String, query: String) -> GPodderURLProtocolResponse {
        switch path {
        case "/index.php/apps/gpoddersync/subscriptions":
            return .json("{\"add\":[],\"remove\":[],\"timestamp\":0}")
        case "/index.php/apps/gpoddersync/episode_action" where query == "since=0" || query == "since=12":
            guard state.uploadedActions.isEmpty else { return uploadedActionResponse() }
            return .json([
                "{\"actions\":[{\"podcast\":\"https://example.com/feed.xml\",\"episode\":\"",
                "https://example.com/one.mp3\",\"guid\":\"one\",\"action\":\"PLAY\",\"timestamp\":\"",
                "2021-10-06T11:49:23\",\"position\":900,\"total\":900},",
                "{\"podcast\":\"https://example.com/feed.xml\",\"episode\":\"https://example.com/two.mp3\",\"guid\":\"",
                "two\",\"action\":\"play\",\"timestamp\":\"2023-11-14T22:13:30.5\"}],\"timestamp\":1700000020}"
            ].joined())
        case "/index.php/apps/gpoddersync/episode_action/create":
            return .json("{\"update_urls\":[[\"https://old.example/feed.xml\"," +
                "\"https://new.example/feed.xml\"]],\"timestamp\":1700000021}")
        default:
            return .status(404)
        }
    }
    private static func uploadedActionResponse() -> GPodderURLProtocolResponse {
        guard let actions = try? JSONEncoder().encode(state.uploadedActions),
              let value = String(bytes: actions, encoding: .utf8) else {
            return .status(500)
        }
        return .json(#"{"actions":\#(value),"timestamp":1700000022}"#)
    }


    private static func malformedResponse(for path: String, query: String) -> GPodderURLProtocolResponse {
        if path == "/index.php/apps/gpoddersync/subscriptions", query == "since=0" {
            return .json("{\"add\":[],\"remove\":[],\"timestamp\":0}")
        }
        return .json("not-json")
    }
}

private struct GPodderURLProtocolResponse {
    let statusCode: Int
    let body: Data
    let headers: [String: String]

    static func json(_ value: String, statusCode: Int = 200) -> Self {
        Self(statusCode: statusCode, body: Data(value.utf8), headers: ["Content-Type": "application/json"])
    }

    static func status(_ statusCode: Int) -> Self {
        Self(statusCode: statusCode, body: Data(), headers: [:])
    }
}

private struct GPodderRecordedRequest: Sendable {
    let url: URL
    let path: String
    let query: String?
    let method: String?
    let authorization: String?
    let cookie: String?
    let body: Data?
}

private final class GPodderURLProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var scenario: GPodderURLProtocolScenario = .nextcloud
    private var recordedRequests: [GPodderRecordedRequest] = []
    private var recordedActions: [GPodderEpisodeAction] = []

    func configure(_ scenario: GPodderURLProtocolScenario) {
        lock.withLock {
            self.scenario = scenario
            recordedRequests = []
            recordedActions = []
        }
    }

    func record(_ request: URLRequest, body: Data?) -> GPodderURLProtocolScenario {
        lock.withLock {
            let path = request.url?.path ?? ""
            let method = request.httpMethod
            recordedRequests.append(GPodderRecordedRequest(
                url: request.url!,
                path: path,
                query: request.url?.query,
                method: method,
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                cookie: request.value(forHTTPHeaderField: "Cookie"),
                body: body
            ))
            if path == "/index.php/apps/gpoddersync/episode_action/create",
               method == "POST",
               let body,
               let actions = try? JSONDecoder().decode([GPodderEpisodeAction].self, from: body) {
                recordedActions = actions
            }
            return scenario
        }
    }

    var requests: [GPodderRecordedRequest] {
        lock.withLock { recordedRequests }
    }

    var uploadedActions: [GPodderEpisodeAction] {
        lock.withLock { recordedActions }
    }
}
// swiftlint:enable file_length
