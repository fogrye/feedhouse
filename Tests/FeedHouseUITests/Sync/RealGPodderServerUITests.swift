import Foundation
import XCTest

// Opt in with FEEDHOUSE_REAL_SERVER_URL and FEEDHOUSE_REAL_SERVER_API_KEY. The API key
// provisions a fresh sync login per run; the app uses the real gPodder API.
final class RealGPodderServerUITests: FeedHouseUITestCase, @unchecked Sendable {
    private let feed = "https://fixtures.feedhouse.example/atlas.xml"
    private let session = URLSession(configuration: .ephemeral)

    @MainActor
    func testPlayedActionRoundTripsThroughRealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let serverString = environment["FEEDHOUSE_REAL_SERVER_URL"],
              let apiKey = environment["FEEDHOUSE_REAL_SERVER_API_KEY"] else {
            throw XCTSkip("Set FEEDHOUSE_REAL_SERVER_URL and FEEDHOUSE_REAL_SERVER_API_KEY to run against goPodder")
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

        launch(scenario: "alreadyFollowing")
        connectGPodder(to: server, username: username, password: password, timeout: 20)
        markFirstEpisodePlayed()
        // Marking played waits in the outbox for the next scheduled exchange; Sync Now sends it.
        syncGPodderNow()
        let localAction = try await waitForAction(endpoint, headers: syncHeaders, guid: "atlas-001")
        XCTAssertEqual(localAction["podcast"] as? String, feed)
        XCTAssertEqual(localAction["action"] as? String, "play")
        XCTAssertEqual(localAction["position"] as? Int, 1_979)
        // goPodder stores no timestamp for zone-suffixed values, so this fails if FeedHouse sends `...Z` again.
        XCTAssertNotNil(localAction["timestamp"] as? String, "goPodder dropped FeedHouse's action timestamp")
        XCTAssertNotNil(localAction["device"] as? String)

        let remoteAction: [String: Any] = [
            "podcast": feed,
            "episode": "https://fixtures.feedhouse.example/atlas-002.mp3",
            "guid": "atlas-002",
            "action": "play",
            // Plain UTC, as AntennaPod sends it.
            "timestamp": Date().addingTimeInterval(2).formatted(
                .iso8601.year().month().day().dateSeparator(.dash).dateTimeSeparator(.standard)
                    .time(includingFractionalSeconds: false).timeSeparator(.colon)
            ),
            "position": 1_400,
            "started": 1,
            "total": 1_400,
            "device": "remote-integration-client"
        ]
        let (posted, _) = try await request(endpoint, method: "POST", headers: syncHeaders, json: [remoteAction])
        XCTAssertEqual(posted, 200)
        let storedRemote = try await waitForAction(endpoint, headers: syncHeaders, guid: "atlas-002")
        XCTAssertEqual(storedRemote["position"] as? Int, 1_400)

        syncGPodderNow()
        // Played rows offer Play Again in the podcast's episode list.
        openLibraryPodcast()
        let secondPlayed = app.buttons["Play from beginning Second Bearings"]
        XCTAssertTrue(secondPlayed.waitForExistence(timeout: 20), "Server-originated progress did not reach the Library")
        openGPodderSettings()
        let repair = app.buttons["sync.repair"]
        XCTAssertTrue(repair.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: repair
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed)
        repair.tap()
        openLibraryPodcast()
        XCTAssertTrue(secondPlayed.waitForExistence(timeout: 20), "Repair must retain server-originated progress")
        let firstPlayed = app.buttons["Play from beginning First Coordinates"]
        XCTAssertTrue(firstPlayed.waitForExistence(timeout: 20), "Full repair must retain locally completed episodes")
    }

    @MainActor
    private func markFirstEpisodePlayed() {
        openLibraryEpisode(named: "First Coordinates")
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
