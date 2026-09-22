import XCTest

final class GPodderProtocolUITests: PodKnotUITestCase {
    private let username = "ui-request-user"
    private let password = "ui-request-password"
    private let deviceID = "podknot-ui-test-device"
    private let sessionCookie = "sessionid=gpodder-test-session"

    @MainActor
    func testStandardServerConnectsAndUploadsPlayedEpisodeWithSessionCookie() throws {
        let server = try GPodderTestServer(mode: .standard)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        connect(to: server.url)

        let connected = app.descendants(matching: .any)["sync.connected"]
        XCTAssertTrue(connected.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Connected as \(username)"].exists)
        assertStandardConnection(server.orderedRequests, server: server)

        openEpisode()
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        let actionRequest = try XCTUnwrap(server.waitForAction(timeout: 10))
        XCTAssertEqual(actionRequest.method, "POST")
        XCTAssertEqual(actionRequest.path, "/api/2/episodes/\(username).json")
        XCTAssertNil(actionRequest.query)
        XCTAssertEqual(actionRequest.headers["cookie"], sessionCookie)
        let actions = try XCTUnwrap(try JSONSerialization.jsonObject(with: actionRequest.body) as? [[String: Any]])
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(action["action"] as? String, "play")
        XCTAssertEqual(action["guid"] as? String, "atlas-001")
        XCTAssertEqual(action["device"] as? String, deviceID)
        XCTAssertEqual(server.storedEpisodeActions.count, 1)
        XCTAssertTrue(NSDictionary(dictionary: try XCTUnwrap(server.storedEpisodeActions.first)).isEqual(to: action))

        let requests = server.orderedRequests
        assertStandardConnection(Array(requests.prefix(8)), server: server)
        assertStandardActionSync(Array(requests.dropFirst(8)), server: server)
    }

    @MainActor
    func testInvalidStandardCredentialsRemainDisconnectedWithSetupError() throws {
        let server = try GPodderTestServer(mode: .standard)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        openGPodderSettings()
        fillCredentials(serverURL: server.url, secret: "wrong-password")
        app.buttons["sync.connect"].tap()

        let alert = app.alerts["gPodder Sync"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.staticTexts["Invalid username or password"].exists)
        XCTAssertTrue(app.textFields["sync.serverURL"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["sync.connected"].exists)
        XCTAssertFalse(app.buttons["sync.disconnect"].exists)

        let requests = server.orderedRequests
        XCTAssertEqual(requests.map(\.method), ["GET"])
        XCTAssertEqual(requests.map(\.path), ["/index.php/apps/gpoddersync/subscriptions"])
        XCTAssertEqual(requests.map(\.query), ["since=0"])
        let wrongAuthorization = "Basic \(Data("\(username):wrong-password".utf8).base64EncodedString())"
        XCTAssertEqual(requests.first?.headers["authorization"], wrongAuthorization)
        XCTAssertNil(requests.first?.headers["cookie"])
        XCTAssertTrue(server.storedEpisodeActions.isEmpty)
    }

    @MainActor
    func testDisconnectRemovesRestoredAccountAndPreventsRelaunchSync() throws {
        let server = try GPodderTestServer(mode: .standard)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        connect(to: server.url)
        XCTAssertTrue(app.descendants(matching: .any)["sync.connected"].waitForExistence(timeout: 10))
        assertStandardConnection(server.orderedRequests, server: server)

        launch(scenario: "alreadyFollowing", resetState: false)
        openGPodderSettings()
        XCTAssertTrue(app.descendants(matching: .any)["sync.connected"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sync.disconnect"].exists)
        let requests = server.orderedRequests
        assertStandardConnection(Array(requests.prefix(8)), server: server)
        assertStandardLifecycleSyncs(Array(requests.dropFirst(8)), server: server)

        app.buttons["sync.disconnect"].tap()
        XCTAssertTrue(app.textFields["sync.serverURL"].waitForExistence(timeout: 5))
        let requestCountAfterDisconnect = server.orderedRequests.count

        launch(scenario: "alreadyFollowing", resetState: false)
        openGPodderSettings()
        XCTAssertTrue(app.textFields["sync.serverURL"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["sync.connected"].exists)
        let noTraffic = expectation(description: "no authenticated sync after disconnect")
        XCTAssertEqual(XCTWaiter.wait(for: [noTraffic], timeout: 1), .timedOut)
        XCTAssertEqual(server.orderedRequests.count, requestCountAfterDisconnect)
        XCTAssertTrue(server.storedEpisodeActions.isEmpty)
    }

    @MainActor
    private func connect(to serverURL: URL) {
        openGPodderSettings()
        fillCredentials(serverURL: serverURL, secret: password)
        let connect = app.buttons["sync.connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
    }

    @MainActor
    private func openGPodderSettings() {
        tab("Settings").tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))
        let gPodder = app.buttons["settings.sync.gpodder"]
        XCTAssertTrue(gPodder.waitForExistence(timeout: 5))
        gPodder.tap()
    }

    @MainActor
    private func fillCredentials(serverURL: URL, secret: String) {
        let server = app.textFields["sync.serverURL"]
        let user = app.textFields["sync.username"]
        let password = app.secureTextFields["sync.secret"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.tap()
        server.typeText(serverURL.absoluteString)
        user.tap()
        user.typeText(username)
        password.tap()
        password.typeText(secret)
    }

    @MainActor
    private func openEpisode() {
        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.navigationBars["Episode Info"].waitForExistence(timeout: 5))
    }

    private func assertStandardConnection(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        assertRequests(
            requests,
            methods: ["GET", "POST", "POST", "GET", "POST", "POST", "GET", "GET"],
            paths: [
                "/index.php/apps/gpoddersync/subscriptions",
                "/api/2/auth/\(username)/login.json",
                "/api/2/devices/\(username)/\(deviceID).json",
                "/index.php/apps/gpoddersync/subscriptions",
                "/api/2/auth/\(username)/login.json",
                "/api/2/devices/\(username)/\(deviceID).json",
                "/api/2/subscriptions/\(username)/\(deviceID).json",
                "/api/2/episodes/\(username).json"
            ],
            queries: ["since=0", nil, nil, "since=0", nil, nil, "since=0", "since=0"],
            authentication: [
                server.basicAuthorization, server.basicAuthorization, sessionCookie, server.basicAuthorization,
                server.basicAuthorization, sessionCookie, sessionCookie, sessionCookie
            ]
        )
    }

    private func assertStandardSync(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        assertRequests(
            requests,
            methods: ["GET", "POST", "POST", "GET", "GET"],
            paths: [
                "/index.php/apps/gpoddersync/subscriptions",
                "/api/2/auth/\(username)/login.json",
                "/api/2/devices/\(username)/\(deviceID).json",
                "/api/2/subscriptions/\(username)/\(deviceID).json",
                "/api/2/episodes/\(username).json"
            ],
            queries: ["since=0", nil, nil, "since=0", "since=0"],
            authentication: [
                server.basicAuthorization, server.basicAuthorization, sessionCookie, sessionCookie, sessionCookie
            ]
        )
    }

    private func assertStandardLifecycleSyncs(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        guard !requests.isEmpty else {
            return XCTFail("Expected at least one standard lifecycle sync")
        }
        guard requests.count.isMultiple(of: 5) else {
            return XCTFail("Expected complete standard lifecycle syncs, got \(requests.count) requests")
        }
        for index in stride(from: 0, to: requests.count, by: 5) {
            assertStandardSync(Array(requests[index..<(index + 5)]), server: server)
        }
    }

    private func assertStandardActionSync(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        assertRequests(
            requests,
            methods: ["GET", "POST", "POST", "GET", "GET", "POST"],
            paths: [
                "/index.php/apps/gpoddersync/subscriptions",
                "/api/2/auth/\(username)/login.json",
                "/api/2/devices/\(username)/\(deviceID).json",
                "/api/2/subscriptions/\(username)/\(deviceID).json",
                "/api/2/episodes/\(username).json",
                "/api/2/episodes/\(username).json"
            ],
            queries: ["since=0", nil, nil, "since=0", "since=0", nil],
            authentication: [
                server.basicAuthorization, server.basicAuthorization, sessionCookie,
                sessionCookie, sessionCookie, sessionCookie
            ]
        )
    }

    private func assertRequests(
        _ requests: [GPodderTestRequest],
        methods: [String],
        paths: [String],
        queries: [String?],
        authentication: [String]
    ) {
        XCTAssertEqual(requests.map(\.method), methods)
        XCTAssertEqual(requests.map(\.path), paths)
        XCTAssertEqual(requests.map(\.query), queries)
        XCTAssertEqual(requests.map { $0.headers["authorization"] ?? $0.headers["cookie"] }, authentication)
    }
}
