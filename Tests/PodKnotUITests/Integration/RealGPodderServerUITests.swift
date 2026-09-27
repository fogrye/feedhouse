import Foundation
import XCTest

// Opt in with PODKNOT_REAL_SERVER_URL and PODKNOT_REAL_SERVER_API_KEY. The API key
// provisions a fresh sync login per run; the app uses the real gPodder API.
final class RealGPodderServerUITests: PodKnotUITestCase, @unchecked Sendable {
    private let feed = "https://fixtures.podknot.example/atlas.xml"
    private let session = URLSession(configuration: .ephemeral)

    @MainActor
    func testPlayedActionRoundTripsThroughRealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let serverString = environment["PODKNOT_REAL_SERVER_URL"],
              let apiKey = environment["PODKNOT_REAL_SERVER_API_KEY"] else {
            throw XCTSkip("Set PODKNOT_REAL_SERVER_URL and PODKNOT_REAL_SERVER_API_KEY to run against goPodder")
        }
        let server = try XCTUnwrap(URL(string: serverString))
        let username = "pk" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let password = "Test-" + UUID().uuidString
        let adminHeaders = ["Authorization": "Bearer \(apiKey)"]

        let (created, _) = try await request(
            server.appending(path: "api/v1/users"), method: "POST",
            headers: adminHeaders, json: ["username": username, "password": password]
        )
        XCTAssertEqual(created, 201, "Could not create an isolated sync login")
        guard created == 201 else { return }

        do {
            try await exerciseSync(server: server, username: username, password: password)
        } catch {
            _ = try? await request(
                server.appending(path: "api/v1/users/\(username)"), method: "DELETE", headers: adminHeaders
            )
            throw error
        }
        let (deleted, _) = try await request(
            server.appending(path: "api/v1/users/\(username)"), method: "DELETE", headers: adminHeaders
        )
        XCTAssertEqual(deleted, 204)
    }

    @MainActor
    private func exerciseSync(server: URL, username: String, password: String) async throws {
        let endpoint = server.appending(path: "api/2/episodes/\(username).json")
        let basic = Data("\(username):\(password)".utf8).base64EncodedString()
        let syncHeaders = ["Authorization": "Basic \(basic)"]

        connectApp(server: server, username: username, password: password)
        markFirstEpisodePlayed()
        let localAction = try await waitForAction(endpoint, headers: syncHeaders, guid: "atlas-001")
        XCTAssertEqual(localAction["podcast"] as? String, feed)
        XCTAssertEqual(localAction["action"] as? String, "play")
        XCTAssertEqual(localAction["position"] as? Int, 1_979)

        let remoteAction: [String: Any] = [
            "podcast": feed,
            "episode": "https://fixtures.podknot.example/atlas-002.mp3",
            "guid": "atlas-002",
            "action": "play",
            "timestamp": ISO8601DateFormatter().string(from: Date().addingTimeInterval(2)),
            "position": 1_400,
            "started": 1,
            "total": 1_400,
            "device": "remote-integration-client"
        ]
        let (posted, _) = try await request(endpoint, method: "POST", headers: syncHeaders, json: [remoteAction])
        XCTAssertEqual(posted, 200)
        let storedRemote = try await waitForAction(endpoint, headers: syncHeaders, guid: "atlas-002")
        XCTAssertEqual(storedRemote["position"] as? Int, 1_400)

        tab("Settings").tap()
        app.buttons["settings.sync.gpodder"].tap()
        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        syncNow.tap()
        let configured = app.descendants(matching: .any)["sync.configured"]
        XCTAssertTrue(configured.waitForExistence(timeout: 20), app.descendants(matching: .any)["sync.configured.offline"].label)
        tab("Home").tap()
        if app.buttons["episode.more"].exists {
            app.navigationBars.firstMatch.buttons["BackButton"].tap()
        }
        let secondPlayed = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@ AND value CONTAINS %@", ":atlas-002", "played")
        ).firstMatch
        XCTAssertTrue(secondPlayed.waitForExistence(timeout: 20), "Server-originated progress did not reach Home")
        tab("Settings").tap()
        app.buttons["settings.sync.gpodder"].tap()
        let repair = app.buttons["sync.repair"]
        XCTAssertTrue(repair.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: repair
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed)
        repair.tap()
        tab("Home").tap()
        XCTAssertTrue(secondPlayed.waitForExistence(timeout: 20), "Repair must retain server-originated progress")
        let firstPlayed = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@ AND value CONTAINS %@", ":atlas-001", "played")
        ).firstMatch
        XCTAssertTrue(firstPlayed.waitForExistence(timeout: 20), "Full repair must retain locally completed episodes")
    }

    @MainActor
    private func connectApp(server: URL, username: String, password: String) {
        launch(scenario: "alreadyFollowing")
        tab("Settings").tap()
        app.buttons["settings.sync.gpodder"].tap()
        let urlField = app.textFields["sync.serverURL"]
        XCTAssertTrue(urlField.waitForExistence(timeout: 5))
        urlField.tap()
        urlField.typeText(server.absoluteString)
        let usernameField = app.textFields["sync.username"]
        usernameField.tap()
        usernameField.typeText(username + "\n")
        let passwordField = app.textFields["sync.secret"]
        typeText(password + "\n", into: passwordField)
        app.buttons["sync.connect"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 20))
    }

    @MainActor
    private func markFirstEpisodePlayed() {
        tab("Home").tap()
        let first = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        app.buttons["episode.more"].tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()
    }

    @MainActor
    private func waitForAction(_ url: URL, headers: [String: String], guid: String) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(20)
        repeat {
            let (status, data) = try await request(url, method: "GET", headers: headers)
            XCTAssertEqual(status, 200)
            let response = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let actions = try XCTUnwrap(response["actions"] as? [[String: Any]])
            if let action = actions.first(where: { $0["guid"] as? String == guid }) { return action }
            try await Task.sleep(for: .milliseconds(500))
        } while Date() < deadline
        XCTFail("goPodder did not persist the \(guid) action")
        return [:]
    }

    @MainActor
    private func request(
        _ url: URL, method: String, headers: [String: String], json: Any? = nil
    ) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (header, value) in headers { request.setValue(value, forHTTPHeaderField: header) }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        return (try XCTUnwrap((response as? HTTPURLResponse)?.statusCode), data)
    }
}
