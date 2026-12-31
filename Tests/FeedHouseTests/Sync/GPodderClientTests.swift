import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore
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
            _ = try await makeClient(serverURL: URL(string: "http://sync.example.test")!).testConnection()
            XCTFail("Expected invalid server URL")
        } catch {
            XCTAssertEqual(error as? GPodderError, .invalidServerURL)
        }
        XCTAssertTrue(GPodderURLProtocol.requests.isEmpty)
    }

#if DEBUG
    func testConnectionAllowsLoopbackHTTPForTestServers() async throws {
        _ = try await makeClient(serverURL: URL(string: "http://localhost")!).testConnection()
        XCTAssertEqual(GPodderURLProtocol.requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions"
        ])
    }
#endif

    func testFullRepairAcceptsHTTPPodcastAddressesWithoutAllowingHTTPServer() async throws {
        GPodderURLProtocol.configure(.httpFeed)
        let client = makeClient()

        let capabilities = try await client.testConnection()
        XCTAssertEqual(capabilities, .nextcloud)
        let subscriptions = try await client.pullCurrentSubscriptions()
        XCTAssertEqual(subscriptions.add, ["http://example.com/feed.xml"])
        let actions = try await client.pullEpisodeActions(query: .full)
        XCTAssertEqual(actions.actions.first?.episode, "http://example.com/episode.mp3")
        XCTAssertEqual(GPodderURLProtocol.requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/index.php/apps/gpoddersync/subscriptions",
            "/index.php/apps/gpoddersync/episode_action"
        ])
    }

    func testCancelledRequestPreservesCancellation() async {
        GPodderURLProtocol.configure(.cancelled)
        do {
            _ = try await makeClient().testConnection()
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
    }

    func testStandardGPodderSubscriptionPushUsesPOST() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let body = Data(#"{"add":["https://example.com/added.xml"],"remove":["https://example.com/removed.xml"]}"#.utf8)
        _ = try await makeClient().pushSubscriptions(body: body)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/api/2/auth/alice/login.json",
            "/api/2/devices/alice/phone.json",
            "/api/2/subscriptions/alice/phone.json"
        ])
        XCTAssertEqual(requests.map(\.method), ["GET", "POST", "POST", "POST"])
        let submittedBody = try XCTUnwrap(requests.last?.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: submittedBody) as? [String: [String]])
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
        let body = Data(#"{"add":["https://example.com/added.xml"],"remove":["https://example.com/removed.xml"]}"#.utf8)
        let push = try await client.pushSubscriptions(body: body)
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
        let submittedBody = try XCTUnwrap(requests.last?.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: submittedBody) as? [String: [String]])
        XCTAssertEqual(json["add"], ["https://example.com/added.xml"])
        XCTAssertEqual(json["remove"], ["https://example.com/removed.xml"])
    }
    func testConnectionOnBareNextcloudOriginUsesAppEndpoint() async throws {
        _ = try await makeClient().testConnection()
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), ["/index.php/apps/gpoddersync/subscriptions"])
        XCTAssertEqual(requests.map(\.query), ["since=0"])
    }
    func testConnectionWithExistingNextcloudAppRootAddsExactlyOneSuffix() async throws {
        let client = makeClient(serverURL: URL(string: "https://sync.example.test/deploy/index.php/apps/gpoddersync")!)
        _ = try await client.testConnection()
        XCTAssertEqual(GPodderURLProtocol.requests.map(\.path), [
            "/deploy/index.php/apps/gpoddersync/subscriptions"
        ])
    }

    func testConnectionRejectsMalformedNextcloudProbe() async {
        GPodderURLProtocol.configure(.malformedProbe)
        do {
            _ = try await makeClient().testConnection()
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
    func testDeviceRegistrationSendsTheGivenCaptionAndMobileType() async throws {
        GPodderURLProtocol.configure(.gpodder)
        _ = try await makeClient(deviceCaption: "Test Pod on iPad").pullSubscriptions(since: 0)
        let registration = try XCTUnwrap(
            GPodderURLProtocol.requests.first { $0.path == "/api/2/devices/alice/phone.json" }
        )
        let body = try XCTUnwrap(registration.body)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["caption": "Test Pod on iPad", "type": "mobile"])
    }

    func testCurrentDeviceNameIsAppNameOnADeviceFamily() {
        let name = GPodderDeviceName.current
        let parts = name.components(separatedBy: " on ")
        XCTAssertEqual(parts.count, 2, name)
        XCTAssertFalse(parts[0].isEmpty)
        XCTAssertTrue(["iPhone", "iPad", "Mac"].contains(parts[1]), name)
        XCTAssertEqual(GPodderDeviceName.family(machine: "iPhone17,1", isiOSAppOnMac: false), "iPhone")
        XCTAssertEqual(GPodderDeviceName.family(machine: "iPad16,3", isiOSAppOnMac: false), "iPad")
        XCTAssertEqual(GPodderDeviceName.family(machine: "Mac14,2", isiOSAppOnMac: true), "Mac")
        XCTAssertEqual(GPodderDeviceName.family(machine: "", isiOSAppOnMac: false), "iPhone")
    }
    func testRejectedStandardLoginStopsAfterLoginWithTheEnteredCredentials() async throws {
        GPodderURLProtocol.configure(.loginRejected)
        do {
            _ = try await makeClient().testConnection()
            XCTFail("Expected the login to be rejected")
        } catch {
            XCTAssertEqual(error as? GPodderError, .authentication)
        }
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.map(\.path), ["/index.php/apps/gpoddersync/subscriptions", "/api/2/auth/alice/login.json"])
        XCTAssertEqual(requests.map(\.method), ["GET", "POST"])
        XCTAssertEqual(requests.map(\.query), ["since=0", nil])
        let basic = "Basic \(Data("alice:secret".utf8).base64EncodedString())"
        XCTAssertEqual(requests.map(\.authorization), [basic, basic])
    }
    func testStandardActionPullKeepsUnaggregatedHistory() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let client = makeClient()
        _ = try await client.pullEpisodeActions(query: .incremental(since: 9))
        let requests = GPodderURLProtocol.requests.filter { $0.path == "/api/2/episodes/alice.json" }
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].query, "since=9")
    }
    func testActionWithoutIndividualTimestampKeepsEventTimeAbsent() async throws {
        GPodderURLProtocol.configure(.actionWithoutTimestamp)
        let result = try await makeClient().pullEpisodeActions(query: .full)
        XCTAssertEqual(result.serverTimestamp, 1_790_000_000)
        XCTAssertEqual(result.responseServerTime, Date(timeIntervalSince1970: 1_790_000_000))
        XCTAssertNil(result.actions.first?.timestamp)
        XCTAssertEqual(result.actions.map(\.guid), ["atlas-002"])
    }

    func testPersistedServerKindSkipsProbeAndPreservesActionCursor() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let capabilities: GPodderServerKind = .standard
        let client = makeClient(persistedCapabilities: capabilities)
        let result = try await client.pullEpisodeActions(query: .incremental(since: 9))
        XCTAssertEqual(result.serverTimestamp, 17)
        XCTAssertFalse(GPodderURLProtocol.requests.contains {
            $0.path == "/index.php/apps/gpoddersync/subscriptions"
        })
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
            let requests = GPodderURLProtocol.requests
            XCTAssertEqual(requests.filter { $0.path == "/api/2/episodes/alice.json" }.count,
                           scenario == .queryUnauthorized ? 2 : 1)
            XCTAssertEqual(requests.filter { $0.path == "/api/2/auth/alice/login.json" }.count,
                           scenario == .queryUnauthorized ? 2 : 1)
        }
    }
    func testExpiredCookieRelogsInAndReplaysOnce() async throws {
        GPodderURLProtocol.configure(.expiredCookieOnce)
        let result = try await makeClient().pullSubscriptions(since: 8)
        XCTAssertEqual(result.timestamp, 11)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.filter { $0.path == "/api/2/auth/alice/login.json" }.count, 2)
        XCTAssertEqual(requests.filter { $0.path == "/api/2/subscriptions/alice/phone.json" }.count, 2)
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
        // Detection, login and device registration happen once; every later request rides on the session cookie.
        let setup = ["/index.php/apps/gpoddersync/subscriptions", "/api/2/auth/alice/login.json",
                     "/api/2/devices/alice/phone.json"]
        XCTAssertEqual(requests.prefix(3).map(\.path), setup)
        let afterSetup = requests.dropFirst(setup.count)
        XCTAssertEqual(afterSetup.count, 3)
        XCTAssertTrue(afterSetup.allSatisfy { $0.cookie == "sessionid=test-session" })
    }
    /// Launch starts the first exchange and the Up Next poll together.
    func testRequestsMadeTogetherShareOneSignIn() async throws {
        GPodderURLProtocol.configure(.feedhouse)
        let client = makeClient()
        async let info = client.feedhouseInfo()
        async let updates = client.feedhouseUpdates(since: 1)
        async let more = client.feedhouseUpdates(since: 2)
        _ = try await (info, updates, more)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.filter { $0.path == "/api/2/auth/alice/login.json" }.count, 1)
        XCTAssertEqual(requests.filter { $0.path == "/api/2/devices/alice/phone.json" }.count, 1)
    }

    func testFeedHouseInfoDecodesCapabilitiesAndIgnoresUnknownOnes() async throws {
        GPodderURLProtocol.configure(.feedhouse)
        let info = try await makeClient().feedhouseInfo()
        XCTAssertEqual(info?.version, "abc123")
        XCTAssertEqual(info?.capabilities, ["updates", "priority", "telepathy", "direct"])
        XCTAssertTrue(info?.supports("updates") == true)
        let requests = GPodderURLProtocol.requests
        XCTAssertEqual(requests.last?.path, "/api/feedhouse/v1/info.json")
        XCTAssertEqual(requests.last?.cookie, "sessionid=test-session")
    }

    func testFeedHouseInfoIsNilFor404AndForeignServices() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let plain = try await makeClient().feedhouseInfo()
        XCTAssertNil(plain)
        GPodderURLProtocol.configure(.foreignInfo)
        let foreign = try await makeClient().feedhouseInfo()
        XCTAssertNil(foreign)
    }

    func testFeedHouseInfoSendsNothingToNextcloud() async throws {
        GPodderURLProtocol.configure(.nextcloud)
        let client = makeClient(persistedCapabilities: .nextcloud)
        let info = try await client.feedhouseInfo()
        XCTAssertNil(info)
        XCTAssertTrue(GPodderURLProtocol.requests.isEmpty)
    }

    func testFeedHouseInfoPropagatesServerErrors() async {
        GPodderURLProtocol.configure(.server)
        do {
            _ = try await makeClient(persistedCapabilities: .standard).feedhouseInfo()
            XCTFail("A 5xx is not a plain gPodder server")
        } catch {
            XCTAssertNotNil(error as? GPodderError)
        }
    }

    func testFeedHouseInfoDropsSourcesWithoutAnIdOrName() {
        let body = """
        {"service":"feedhouse-proxy","sources":[{"id":"a","name":"A"},{"id":"b"},{"name":"C"},
        {"id":"d","name":"D","hosts":["d.example"]}]}
        """
        XCTAssertEqual(
            FeedHouseServerInfo.decode(Data(body.utf8))?.sources,
            [ProxySearchSource(id: "a", name: "A"), ProxySearchSource(id: "d", name: "D", hosts: ["d.example"])]
        )
    }

    func testSourceSearchEncodesAPastedLinkAndSkipsUnusableResults() async throws {
        GPodderURLProtocol.configure(.feedhouse)
        let link = "https://video.example/watch?v=a+b&list=c"
        let results = try await makeClient().feedhouseSearch(source: "videos", query: link)

        XCTAssertEqual(results, [DirectoryPodcast(title: "A", feedURL: URL(string: "https://p.example/a.xml")!)])
        let request = try XCTUnwrap(GPodderURLProtocol.requests.last)
        XCTAssertEqual(request.path, "/api/feedhouse/v1/search/alice.json")
        XCTAssertFalse(request.url.absoluteString.contains("+"))
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items, [
            URLQueryItem(name: "source", value: "videos"), URLQueryItem(name: "q", value: link),
            URLQueryItem(name: "limit", value: "25")
        ])
    }

    func testSourceSearchFailuresAreErrors() async {
        for status in [404, 502] {
            GPodderURLProtocol.configure(.feedhouseSearchStatus(status))
            do {
                _ = try await makeClient().feedhouseSearch(source: "videos", query: "atlas")
                XCTFail("\(status) is not an empty result")
            } catch {
                XCTAssertNotNil(error as? GPodderError)
            }
        }
    }

    func testFeedHouseUpdatesAndPriorityRoutesAndLenientDecoding() async throws {
        GPodderURLProtocol.configure(.feedhouse)
        let client = makeClient()
        let updates = try await client.feedhouseUpdates(since: 5)
        XCTAssertEqual(updates.timestamp, 77)
        XCTAssertEqual(updates.episodes.count, 4)
        XCTAssertEqual(updates.episodes[0].duration, 61.5)
        XCTAssertEqual(updates.episodes[0].transcripts, [
            ProxyTranscript(url: "https://p.example/t.json?v=aaaaaaaaaaaa", type: "application/json")
        ])
        XCTAssertEqual(updates.episodes[0].chapters, "https://p.example/c.json?v=bbbbbbbbbbbb")
        XCTAssertNil(updates.episodes[0].segments)
        XCTAssertEqual(updates.episodes[0].fileTimelineSize, 48_123_456)
        XCTAssertEqual(updates.episodes[1].transcripts, [])
        XCTAssertNil(updates.episodes[1].enclosure)
        XCTAssertNil(updates.episodes[1].fileTimelineSize, "No timeline field is the ad-free timeline")
        XCTAssertNil(updates.episodes[2].fileTimelineSize, "An explicit ad-free timeline")
        XCTAssertEqual(updates.episodes[3].fileTimelineSize, 0, "A file timeline without a size can't be checked")
        let request = try XCTUnwrap(GPodderURLProtocol.requests.last)
        XCTAssertEqual(request.path, "/api/feedhouse/v1/updates/alice.json")
        XCTAssertEqual(request.query, "since=5")

        try await client.feedhousePriority([
            ProxyPriorityEpisode(feed: "https://p.example/f.xml", guid: "g1", enclosure: "https://e.example/1.mp3")
        ])
        let post = try XCTUnwrap(GPodderURLProtocol.requests.last)
        XCTAssertEqual(post.path, "/api/feedhouse/v1/priority/alice.json")
        XCTAssertEqual(post.method, "POST")
        let body = try XCTUnwrap(post.body)
        XCTAssertEqual(
            try JSONDecoder().decode([String: [ProxyPriorityEpisode]].self, from: body)["episodes"]?.first?.guid, "g1"
        )
    }
    func testMismatchReportIsPostedToTheProxyWithOnlyTheKnownFields() async throws {
        GPodderURLProtocol.configure(.feedhouseMismatch(204))
        let client = makeClient()
        try await client.feedhouseMismatch(ProxyMismatchReport(
            feed: "https://p.example/f.xml", guid: "g1", enclosure: "https://e.example/1.mp3",
            size: 48_000_001, source: .stream, url: "https://cdn.example/1.mp3"
        ))
        let request = try XCTUnwrap(GPodderURLProtocol.requests.last)
        XCTAssertEqual(request.path, "/api/feedhouse/v1/mismatch/alice.json")
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.cookie, "sessionid=test-session")
        let body = try XCTUnwrap(request.body)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["feed"] as? String, "https://p.example/f.xml")
        XCTAssertEqual(object["guid"] as? String, "g1")
        XCTAssertEqual(object["enclosure"] as? String, "https://e.example/1.mp3")
        XCTAssertEqual(object["size"] as? Int, 48_000_001)
        XCTAssertEqual(object["source"] as? String, "stream")
        XCTAssertEqual(object["url"] as? String, "https://cdn.example/1.mp3")

        try await client.feedhouseMismatch(ProxyMismatchReport(
            feed: "https://p.example/f.xml", guid: "g1", enclosure: "https://e.example/1.mp3",
            size: 7, source: .download, url: nil
        ))
        let download = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: try XCTUnwrap(GPodderURLProtocol.requests.last?.body)
        ) as? [String: Any])
        XCTAssertEqual(download["source"] as? String, "download")
        XCTAssertNil(download["url"], "An unknown address is left out")
    }

    func testMismatchAnswersOf404And400AreDroppedAndOtherFailuresThrow() async throws {
        let report = ProxyMismatchReport(
            feed: "https://p.example/f.xml", guid: "g1", enclosure: "https://e.example/1.mp3",
            size: 7, source: .download, url: nil
        )
        for status in [404, 400] {
            GPodderURLProtocol.configure(.feedhouseMismatch(status))
            try await makeClient().feedhouseMismatch(report)
        }
        GPodderURLProtocol.configure(.feedhouseMismatch(500))
        do {
            try await makeClient().feedhouseMismatch(report)
            XCTFail("A server error is a failure")
        } catch {
            XCTAssertNotNil(error as? GPodderError)
        }
    }

    func testCapturedPlaybackBodyIsSentUnchangedAndNeverFiltered() async throws {
        GPodderURLProtocol.configure(.actions)
        let client = makeClient()
        let body = Data(#"[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/episode.mp3","action":"play","timestamp":"2023-11-14T22:13:20Z","position":0},{"podcast":"https://example.com/feed.xml","episode":"https://example.com/episode.mp3","action":"play","timestamp":"2023-11-14T22:13:21Z","position":123}]"#.utf8)
        let initialPull = try await client.pullEpisodeActions(query: .incremental(since: 12))
        let push = try await client.pushEpisodeActions(body: body)
        assertInitialActionPull(initialPull)
        XCTAssertEqual(push.serverTimestamp, 1_700_000_021)
        XCTAssertEqual(GPodderURLProtocol.requests.last?.body, body)
        XCTAssertEqual(GPodderURLProtocol.uploadedActions.map(\.position), [0, 123])
    }

    func testStandardCapturedBodyIsSentByteForByte() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let body = Data(#"[{"action":"new","podcast":"https://example.com/feed.xml","episode":"https://example.com/episode.mp3","timestamp":"2023-11-14T22:13:20Z"}]"#.utf8)
        let result = try await makeClient().pushEpisodeActions(body: body)
        XCTAssertEqual(result.serverTimestamp, 1_700_000_021)
        XCTAssertEqual(GPodderURLProtocol.requests.last?.body, body)
    }

    func testEncodedActionTimestampIsPlainUTCAndDecodesBack() throws {
        let action = GPodderEpisodeAction(
            podcast: "https://example.com/feed.xml", episode: "https://example.com/episode.mp3",
            action: "play", timestamp: 1_793_181_600, position: 5
        )
        let data = try JSONEncoder().encode(action)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["timestamp"] as? String, "2026-10-28T10:00:00")
        XCTAssertEqual(try JSONDecoder().decode(GPodderEpisodeAction.self, from: data).timestamp, 1_793_181_600)
    }

    func testStoredZoneSuffixedTimestampsStillDecode() throws {
        for stamp in ["2023-11-14T22:13:20Z", "2023-11-14T22:13:20+00:00", "2023-11-14T22:13:20.000Z",
                      "2023-11-14T22:13:20", "1700000000"] {
            let body = Data(#"{"podcast":"https://example.com/f.xml","episode":"https://example.com/e.mp3","action":"play","timestamp":"\#(stamp)"}"#.utf8)
            XCTAssertEqual(try JSONDecoder().decode(GPodderEpisodeAction.self, from: body).timestamp, 1_700_000_000, stamp)
        }
    }

    func testStandardPushAcceptsDownloadAndDeleteActions() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let body = Data(#"[{"action":"download","podcast":"https://example.com/feed.xml","episode":"https://example.com/e1.mp3","timestamp":"2023-11-14T22:13:20"},{"action":"delete","podcast":"https://example.com/feed.xml","episode":"https://example.com/e1.mp3","timestamp":"2023-11-14T22:13:21"}]"#.utf8)
        let result = try await makeClient().pushEpisodeActions(body: body)
        XCTAssertEqual(result.serverTimestamp, 1_700_000_021)
        XCTAssertEqual(GPodderURLProtocol.requests.last?.body, body)
    }

    func testPushRejectsUnknownActions() async {
        GPodderURLProtocol.configure(.gpodder)
        let body = Data(#"[{"action":"stream","podcast":"https://example.com/feed.xml","episode":"https://example.com/e1.mp3","timestamp":"2023-11-14T22:13:20"}]"#.utf8)
        do {
            _ = try await makeClient().pushEpisodeActions(body: body)
            XCTFail("Expected malformed request")
        } catch {
            XCTAssertEqual(error as? GPodderError, .malformedResponse)
        }
    }

    func testStandardLogoutPostsWithTheSessionCookie() async throws {
        GPodderURLProtocol.configure(.gpodder)
        let client = makeClient()
        _ = try await client.pullSubscriptions(since: 1)
        await client.logout()
        let logout = try XCTUnwrap(GPodderURLProtocol.requests.last)
        XCTAssertEqual(logout.path, "/api/2/auth/alice/logout.json")
        XCTAssertEqual(logout.method, "POST")
        XCTAssertEqual(logout.cookie, "sessionid=test-session")
        // The cleared session logs in again on next use instead of replaying a dead cookie.
        _ = try await client.pullSubscriptions(since: 1)
        XCTAssertEqual(GPodderURLProtocol.requests.filter { $0.path == "/api/2/auth/alice/login.json" }.count, 2)
    }

    func testLogoutBeforeAnyLoginSendsNothing() async {
        GPodderURLProtocol.configure(.gpodder)
        await makeClient(persistedCapabilities: .standard).logout()
        XCTAssertTrue(GPodderURLProtocol.requests.isEmpty)
    }

    func testNextcloudLogoutSendsNothing() async throws {
        let client = makeClient(persistedCapabilities: .nextcloud)
        _ = try await client.pullSubscriptions(since: 0)
        let before = GPodderURLProtocol.requests.count
        await client.logout()
        XCTAssertEqual(GPodderURLProtocol.requests.count, before)
    }

    func testMalformedSuccessfulResponsesCannotAcknowledgeOrAdvanceCursor() async throws {
        let capabilities: GPodderServerKind = .nextcloud
        let malformed = [
            #"{"error":"temporarily unavailable","timestamp":42,"add":[]}"#,
            #"{"add":"invalid","timestamp":42}"#,
            #"{"add":[],"timestamp":1.5}"#,
            #"{"add":[],"timestamp":1e309}"#
        ]
        for response in malformed {
            GPodderURLProtocol.configure(.customResponse(response))
            let client = makeClient(persistedCapabilities: capabilities)
            do {
                _ = try await client.pullSubscriptions(since: 1)
                XCTFail("Accepted malformed response: \(response)")
            } catch GPodderError.malformedResponse {}
        }
        for response in [#"{"errors":[],"timestamp":42}"#, "{}", #"{"timestamp":43,"update_urls":[["old"]]}"#] {
            GPodderURLProtocol.configure(.customResponse(response))
            let client = makeClient(persistedCapabilities: capabilities)
            do {
                _ = try await client.pushEpisodeActions(body: Data(#"[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/e.mp3","action":"play","timestamp":42,"position":30}]"#.utf8))
                XCTFail("Acknowledged malformed response: \(response)")
            } catch GPodderError.malformedResponse {}
            XCTAssertEqual(GPodderURLProtocol.requests.count, 1)
        }
    }
    func testRetryAfterSecondsPreservesServerDeadline() async throws {
        GPodderURLProtocol.configure(.retryAfterSeconds)
        let client = makeClient(persistedCapabilities: .nextcloud)
        let before = Date()
        do {
            _ = try await client.pullSubscriptions(since: 1)
            XCTFail("Accepted rate-limited response")
        } catch GPodderError.retryAfter(let code, let date) {
            XCTAssertEqual(code, 503)
            XCTAssertGreaterThanOrEqual(date, before.addingTimeInterval(119))
            XCTAssertLessThan(date, Date().addingTimeInterval(121))
        }
    }


    func testBareActionHistoryCannotBecomeIncrementalCursor() async throws {
        GPodderURLProtocol.configure(.customResponse(#"[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/e.mp3","action":"play","position":30}]"#))
        let client = makeClient(persistedCapabilities: .nextcloud)
        let full = try await client.pullEpisodeActions(query: .full)
        XCTAssertNil(full.serverTimestamp)
        XCTAssertNil(full.actions[0].timestamp)
        do {
            _ = try await client.pullEpisodeActions(query: .incremental(since: 5))
            XCTFail("Accepted cursorless delta")
        } catch GPodderError.malformedResponse {}
    }

    func testOutOfRangePlaybackValuesAreAbsent() async throws {
        let capabilities: GPodderServerKind = .nextcloud
        GPodderURLProtocol.configure(.customResponse(#"{"actions":[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/e.mp3","action":"play","position":-1,"started":-1,"total":-1}],"timestamp":45}"#))
        let valid = try await makeClient(persistedCapabilities: capabilities).pullEpisodeActions(query: .full)
        XCTAssertNil(valid.actions[0].position)
        XCTAssertNil(valid.actions[0].total)
        GPodderURLProtocol.configure(.customResponse(#"{"actions":[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/e.mp3","action":"play","position":120,"total":0}],"timestamp":45}"#))
        let unknownTotal = try await makeClient(persistedCapabilities: capabilities).pullEpisodeActions(query: .full)
        XCTAssertEqual(unknownTotal.actions[0].position, 120)
        XCTAssertNil(unknownTotal.actions[0].total)
        GPodderURLProtocol.configure(.customResponse(#"{"actions":[{"podcast":"https://example.com/feed.xml","episode":"https://example.com/e.mp3","action":"play","position":-2,"started":30}],"timestamp":45}"#))
        let negative = try await makeClient(persistedCapabilities: capabilities).pullEpisodeActions(query: .full)
        XCTAssertNil(negative.actions[0].position)
        XCTAssertEqual(negative.actions[0].started, 30)
    }
    func testAuthenticationServerAndMalformedResponsesAreMapped() async {
        await assertError(.authentication, scenario: .authentication)
        await assertError(.server(503), scenario: .server)
        await assertError(.malformedResponse, scenario: .malformed)
        await assertError(.rateLimited, scenario: .rateLimited)
        await assertError(.authentication, scenario: .loginRedirect)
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
    private func makeClient(
        serverURL: URL = URL(string: "https://sync.example.test")!,
        persistedCapabilities: GPodderServerKind? = nil,
        deviceCaption: String = "FeedHouse on iPhone"
    ) -> GPodderClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GPodderURLProtocol.self]
        return GPodderClient(
            configuration: GPodderConfiguration(serverURL: serverURL, username: "alice", deviceID: "phone"),
            password: "secret",
            session: URLSession(configuration: configuration),
            persistedCapabilities: persistedCapabilities,
            deviceCaption: deviceCaption
        )
    }
}
private enum GPodderURLProtocolScenario: Sendable, Equatable {
    case customResponse(String)
    case expiredCookieOnce
    case nextcloud
    case httpFeed
    case gpodder
    case actionWithoutTimestamp
    case queryUnauthorized
    case queryServerError
    case loginRejected
    case actions
    case authentication
    case server
    case retryAfterSeconds
    case malformed
    case malformedProbe
    case cancelled
    case rateLimited
    case loginRedirect
    case feedhouse
    case foreignInfo
    /// A FeedHouse proxy whose mismatch route answers with this status.
    case feedhouseMismatch(Int)
    /// A FeedHouse proxy whose search route answers with this status.
    case feedhouseSearchStatus(Int)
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
        case .customResponse(let body):
            return .json(body)
        case .retryAfterSeconds:
            return GPodderURLProtocolResponse(statusCode: 503, body: Data(),
                                              headers: ["Retry-After": "120"])
        case .nextcloud:
            return nextcloudResponse(for: path)
        case .httpFeed:
            return httpFeedResponse(for: path)
        case .actions:
            return actionResponse(for: path, query: query)
        case .gpodder:
            return gpodderResponse(for: path, method: request.httpMethod ?? "GET", query: query)
        case .actionWithoutTimestamp where path == "/api/2/episodes/alice.json":
            return .json("""
            {"actions":[{"podcast":"https://fixtures.feedhouse.example/atlas.xml",
            "episode":"https://fixtures.feedhouse.example/atlas-002.mp3",
            "guid":"atlas-002","action":"play","position":1400,"total":1400}],
            "timestamp":1790000000}
            """)
        case .expiredCookieOnce where path == "/api/2/subscriptions/alice/phone.json"
            && GPodderURLProtocol.requests.filter({ $0.path == path }).count == 1:
            return .status(401)
        case .queryUnauthorized where path == "/api/2/episodes/alice.json":
            return .status(401)
        case .queryServerError where path == "/api/2/episodes/alice.json":
            return .status(503)
        case .loginRejected where path == "/api/2/auth/alice/login.json":
            return .status(401)
        case .actionWithoutTimestamp, .queryUnauthorized, .queryServerError, .expiredCookieOnce, .loginRejected:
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
        case .feedhouse:
            return feedhouseResponse(for: path, method: request.httpMethod ?? "GET", query: query, foreign: false)
        case .foreignInfo:
            return feedhouseResponse(for: path, method: request.httpMethod ?? "GET", query: query, foreign: true)
        case .feedhouseMismatch(let status):
            if path == "/api/feedhouse/v1/mismatch/alice.json", request.httpMethod == "POST" { return .status(status) }
            return feedhouseResponse(for: path, method: request.httpMethod ?? "GET", query: query, foreign: false)
        case .feedhouseSearchStatus(let status):
            if path == "/api/feedhouse/v1/search/alice.json" { return .status(status) }
            return feedhouseResponse(for: path, method: request.httpMethod ?? "GET", query: query, foreign: false)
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

    private static func httpFeedResponse(for path: String) -> GPodderURLProtocolResponse {
        switch path {
        case "/index.php/apps/gpoddersync/subscriptions":
            return .json(#"{"add":["http://example.com/feed.xml"],"remove":[],"timestamp":42}"#)
        case "/index.php/apps/gpoddersync/episode_action":
            return .json(#"{"actions":[{"podcast":"http://example.com/feed.xml","episode":"http://example.com/episode.mp3","action":"play","timestamp":42,"position":10}],"timestamp":43}"#)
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
        case "/api/2/auth/alice/logout.json":
            return GPodderURLProtocolResponse(statusCode: 200, body: Data(), headers: [:])
        case "/api/2/devices/alice/phone.json":
            return .json("{}")
        case "/subscriptions/alice.json":
            return .json(#"["https://example.com/current.xml"]"#)
        case "/api/2/subscriptions/alice/phone.json" where method == "POST":
            return .json(#"{"timestamp":11,"update_urls":[]}"#)
        case "/api/2/subscriptions/alice/phone.json":
            return .json(#"{"add":["https://example.com/standard.xml"],"remove":[],"timestamp":11}"#)
        case "/api/2/episodes/alice.json" where method == "GET":
            return .json(#"{"actions":[],"timestamp":17}"#)
        case "/api/2/episodes/alice.json":
            return .json(#"{"timestamp":1700000021,"update_urls":[]}"#)
        default:
            return .status(404)
        }
    }

    private static func actionResponse(for path: String, query: String) -> GPodderURLProtocolResponse {
        switch path {
        case "/index.php/apps/gpoddersync/subscriptions":
            return .json("{\"add\":[],\"remove\":[],\"timestamp\":0}")
        case "/index.php/apps/gpoddersync/episode_action" where query == "since=0" || query == "since=12":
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
    private static func malformedResponse(for path: String, query: String) -> GPodderURLProtocolResponse {
        if path == "/index.php/apps/gpoddersync/subscriptions", query == "since=0" {
            return .json("{\"add\":[],\"remove\":[],\"timestamp\":0}")
        }
        return .json("not-json")
    }

    private static func feedhouseResponse(
        for path: String, method: String, query: String, foreign: Bool
    ) -> GPodderURLProtocolResponse {
        switch path {
        case "/api/feedhouse/v1/info.json":
            if foreign { return .json(#"{"service":"other","capabilities":["updates"]}"#) }
            return .json(#"{"service":"feedhouse-proxy","api":1,"version":"abc123","capabilities":["updates","priority","telepathy","direct"]}"#)
        case "/api/feedhouse/v1/updates/alice.json":
            return .json("""
            {"timestamp":77,"episodes":[{"feed":"https://p.example/f.xml","guid":"g1","enclosure":"https://e.example/1.mp3",
            "duration":61.5,"transcripts":[{"url":"https://p.example/t.json?v=aaaaaaaaaaaa","type":"application/json"}],
            "chapters":"https://p.example/c.json?v=bbbbbbbbbbbb","timeline":"file","size":48123456,"future":1},
            {"feed":"https://p.example/f.xml","guid":"g2"},
            {"feed":"https://p.example/f.xml","guid":"g3","timeline":"ad_free"},
            {"feed":"https://p.example/f.xml","guid":"g4","timeline":"file"}]}
            """)
        case "/api/feedhouse/v1/search/alice.json":
            return .json("""
            {"results":[{"feed":"https://p.example/a.xml","title":"A"},
            {"feed":"ftp://p.example/b.xml","title":"B"},{"feed":"https://p.example/c.xml","title":""},
            {"title":"D"}]}
            """)
        case "/api/feedhouse/v1/priority/alice.json" where method == "POST":
            return .json(#"{"episodes":[{"guid":"g1","status":"ready"}]}"#)
        default:
            return gpodderResponse(for: path, method: method, query: query)
        }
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
