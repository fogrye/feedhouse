import XCTest

final class GPodderProtocolUITests: PodKnotUITestCase, @unchecked Sendable {
    private let username = "ui-request-user"
    private let password = "ui-request-password"
    private let deviceID = "podknot-ui-test-device"
    private let sessionCookie = "sessionid=gpodder-test-session"

    @MainActor
    func testLargeLibraryRelaunchMemory() {
        app.launchArguments.append("--podknot-sync-stress")
        launch(scenario: "syncStress")
        XCTAssertTrue(tab("Library").waitForExistence(timeout: 30))
        app.terminate()

        measure(metrics: [XCTMemoryMetric(application: app)]) {
            launch(scenario: "syncStress", resetState: false)
            XCTAssertTrue(tab("Library").waitForExistence(timeout: 30))
            app.terminate()
        }
    }

    @MainActor
    func testStandardServerConnectsAndUploadsPlayedEpisodeWithSessionCookie() throws {
        let server = try GPodderTestServer(mode: .standard)
        defer { server.stop() }
        server.enableCurrentEpisodeRows()
        launch(scenario: "alreadyFollowing")

        connect(to: server.url)

        let connected = app.descendants(matching: .any)["sync.configured"]
        XCTAssertTrue(connected.waitForExistence(timeout: 10))
        attachScreenshot(named: "gPodder connected Settings")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label == %@",
            "Subscriptions and listening progress sync when the server is available. Downloads, queue, playback settings, and files stay on this iPhone."
        )).firstMatch.exists)
        assertStandardConnection(server.orderedRequests, server: server)

        let requestCountBeforePodcastDetail = server.orderedRequests.count
        openPodcastDetail()
        XCTAssertFalse(server.orderedRequests.dropFirst(requestCountBeforePodcastDetail).contains {
            $0.method == "GET" && $0.path == "/api/2/episodes/\(username).json" &&
                $0.query?.contains("podcast=") == true
        })
        openEpisode()
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        let requestCountBeforePlayback = server.orderedRequests.count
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
        XCTAssertEqual(server.currentEpisodeRows.first?["guid"] as? String, "atlas-001")
        let boundaryRequests = Array(server.orderedRequests.dropFirst(requestCountBeforePlayback))
        XCTAssertFalse(boundaryRequests.contains { $0.method == "GET" && $0.path.contains("subscriptions") })

        let requests = server.orderedRequests
        assertStandardConnection(requests, server: server)
        assertStandardActionSync(requests, server: server)
    }

    @MainActor
    func testNextcloudDetailPullAndPlaybackBoundaryPost() throws {
        let server = try GPodderTestServer(mode: .nextcloud)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        connect(to: server.url)
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 10))
        let initialActionPull = try XCTUnwrap(server.orderedRequests.first {
            $0.method == "GET" && $0.path == "/index.php/apps/gpoddersync/episode_action"
        })
        XCTAssertEqual(initialActionPull.query, "since=0")

        let requestCountBeforePodcastDetail = server.orderedRequests.count
        openPodcastDetail()
        let detailRequests = Array(server.orderedRequests.dropFirst(requestCountBeforePodcastDetail))
        XCTAssertTrue(detailRequests.isEmpty)
        XCTAssertFalse(detailRequests.contains {
            $0.method == "GET" && $0.path == "/index.php/apps/gpoddersync/subscriptions"
        })
        openEpisode()

        let playCard = app.buttons["episode.play"]
        XCTAssertTrue(playCard.waitForExistence(timeout: 5))
        playCard.tap()
        let playPause = app.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Pause")
        playPause.tap()

        // Allow the ten-second boundary coalescing window plus the network exchange.
        let actionRequest = try XCTUnwrap(
            server.waitForAction(timeout: 20), "Requests: \(server.requestPaths)"
        )
        XCTAssertEqual(actionRequest.method, "POST")
        XCTAssertEqual(actionRequest.path, "/index.php/apps/gpoddersync/episode_action/create")
    }

    @MainActor
    func testNavigationAndPlaybackRespondWhileSyncRequestIsHeld() throws {
        let server = try GPodderTestServer(mode: .nextcloud)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")
        connect(to: server.url)
        openPodcastDetail()
        openEpisode()
        app.buttons["episode.play"].tap()
        let player = app.buttons["player.mini.playPause"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        player.tap()
        openGPodderSettings()
        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        XCTAssertTrue(syncNow.isEnabled)
        let previousRequests = server.orderedRequests.count
        server.pauseNextResponse(method: "GET", path: "/index.php/apps/gpoddersync/subscriptions")
        defer { server.resumeHeldResponse() }
        syncNow.tap()
        for _ in 0..<previousRequests {
            _ = server.waitForRequest(timeout: 5)
        }
        var heldRequest: GPodderTestRequest?
        for _ in 0..<10 {
            guard let request = server.waitForRequest(timeout: 5) else { continue }
            if request.path == "/index.php/apps/gpoddersync/subscriptions",
               request.method == "GET" {
                heldRequest = request
                break
            }
        }
        XCTAssertNotNil(heldRequest)

        tab("Library").tap()
        XCTAssertTrue(tab("Library").isSelected)
        let control = app.buttons["player.mini.playPause"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let originalLabel = control.label
        control.tap()
        XCTAssertNotEqual(control.label, originalLabel)
        tab("Home").tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLargeSyncKeepsLibraryUsableAndPersistsRemoteActionCursor() throws {
        let actionCursor = 1_900_000_000
        let remoteSubscriptions = (1 ... 20).map {
            String(format: "https://fixtures.podknot.example/stress-%02d.xml", $0)
        }
        let server = try GPodderTestServer(mode: .standard, remoteSubscriptions: remoteSubscriptions)
        defer { server.stop() }

        app.launchArguments.append("--podknot-sync-stress")
        app.launchArguments.append("--podknot-gpodder-connected")
        launch(
            scenario: "syncStress",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        XCTAssertTrue(app.staticTexts["Loading Library"].waitForExistence(timeout: 5))
        attachScreenshot(named: "10k fixture seeding loading")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 180))
        connect(to: server.url)
        try server.setRemoteEpisodeActions(stressRemoteEpisodeActions(), serverTimestamp: actionCursor)

        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        syncNow.tap()

        tab("Library").tap()
        let library = app.collectionViews.firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.swipeUp()
        let librarySearch = app.searchFields["Search Library"]
        XCTAssertTrue(librarySearch.waitForExistence(timeout: 5))
        librarySearch.tap()
        librarySearch.typeText("Stress Feed 20")
        let stressFeed = app.descendants(matching: .any)["Stress Feed 20, PodKnot"]
        XCTAssertTrue(stressFeed.waitForExistence(timeout: 10))
        stressFeed.tap()

        let seeAllEpisodes = app.descendants(matching: .any)["podcast.detail.seeAllEpisodes"]
        XCTAssertTrue(seeAllEpisodes.waitForExistence(timeout: 5))
        seeAllEpisodes.tap()
        let episodeSearch = app.textFields["Search episodes"]
        XCTAssertTrue(episodeSearch.waitForExistence(timeout: 5))
        episodeSearch.tap()
        episodeSearch.typeText("Stress Episode 20-500")
        let playedEpisode = app.buttons["Replay Stress Episode 20-500"]
        XCTAssertTrue(playedEpisode.waitForExistence(timeout: 30))
        attachScreenshot(named: "10k sync specific played row")

        try server.setRemoteEpisodeActions([], serverTimestamp: actionCursor)
        let requestStart = server.orderedRequests.count
        app.launchArguments.removeAll { $0 == "--podknot-gpodder-connected" }
        launch(
            scenario: "syncStress",
            resetState: false,
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        if app.staticTexts["Loading Library"].exists {
            attachScreenshot(named: "10k cold reopen loading")
        }
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 30))
        XCTAssertEqual(server.orderedRequests.count, requestStart, "Offline restoration must not probe the server")
        openGPodderSettings()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 5))
        app.buttons["sync.now"].tap()

        let actionEndpoint = "/api/2/episodes/\(username).json"
        let cursorAcknowledgement = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                server.orderedRequests.dropFirst(requestStart).contains { request in
                    guard request.method == "GET", request.path == actionEndpoint
                    else {
                        return false
                    }
                    return request.query?.components(separatedBy: "&")
                        .contains("since=\(actionCursor - 1)") == true
                }
            },
            object: app
        )
        XCTAssertEqual(XCTWaiter.wait(for: [cursorAcknowledgement], timeout: 30), .completed)

        tab("Library").tap()
        let coldLibrarySearch = app.searchFields["Search Library"]
        XCTAssertTrue(coldLibrarySearch.waitForExistence(timeout: 10))
        coldLibrarySearch.tap()
        coldLibrarySearch.typeText("Stress Feed 20")
        XCTAssertTrue(app.descendants(matching: .any)["Stress Feed 20, PodKnot"].waitForExistence(timeout: 10))
        app.descendants(matching: .any)["Stress Feed 20, PodKnot"].tap()
        let coldSeeAll = app.descendants(matching: .any)["podcast.detail.seeAllEpisodes"]
        XCTAssertTrue(coldSeeAll.waitForExistence(timeout: 5))
        coldSeeAll.tap()
        let coldEpisodeSearch = app.textFields["Search episodes"]
        XCTAssertTrue(coldEpisodeSearch.waitForExistence(timeout: 5))
        coldEpisodeSearch.tap()
        coldEpisodeSearch.typeText("Stress Episode 20-500")
        XCTAssertTrue(app.buttons["Replay Stress Episode 20-500"].waitForExistence(timeout: 10))
        attachScreenshot(named: "10k cold reopen persisted played row")
    }

    @MainActor
    func testSyncNowKeepsLocalStateAndFullRepairFindsAccountWideSubscription() throws {
        let server = try GPodderTestServer(
            mode: .standard, remoteSubscriptions: ["https://fixtures.podknot.example/atlas.xml"]
        )
        defer { server.stop() }
        launch(scenario: "syncMerge")
        connect(to: server.url)

        let repairOnlyFeed = "https://repair-only.podknot.example/atlas.xml"
        server.replaceRemoteSubscriptionsWithoutDelta([
            "https://fixtures.podknot.example/atlas.xml", repairOnlyFeed
        ])
        let requestStart = server.orderedRequests.count
        app.buttons["sync.now"].tap()
        let delta = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                server.orderedRequests.dropFirst(requestStart).contains {
                    $0.method == "GET" &&
                        $0.path == "/api/2/subscriptions/\(self.username)/\(self.deviceID).json" &&
                        $0.query == "since=99"
                }
            }, object: app
        )
        XCTAssertEqual(XCTWaiter.wait(for: [delta], timeout: 15), .completed)
        let finished = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: app.buttons["sync.now"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 15), .completed)
        XCTAssertFalse(server.orderedRequests.dropFirst(requestStart).contains {
            $0.method == "GET" && $0.path == "/subscriptions/\(username).json"
        })
        tab("Library").tap()
        let remoteFeed = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "repair-only"))
            .firstMatch
        XCTAssertFalse(remoteFeed.exists, "A device delta cannot reveal an account-wide change it did not return")
        XCTAssertTrue(app.staticTexts["Atlas Signals"].exists)

        openGPodderSettings()
        let repair = app.buttons["sync.repair"]
        XCTAssertTrue(repair.waitForExistence(timeout: 5))
        let repairStart = server.orderedRequests.count
        repair.tap()
        tab("Library").tap()
        XCTAssertTrue(remoteFeed.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Atlas Signals"].exists)
        XCTAssertTrue(server.orderedRequests.dropFirst(repairStart).contains {
            $0.method == "GET" && $0.path == "/subscriptions/\(username).json"
        })
    }

    @MainActor
    func testConnectionRetainsLocalSubscriptionsAndCompletionAlongsideRemoteProgress() throws {
        try assertBaseline()
    }

    @MainActor
    private func assertBaseline() throws {
        let feedURL = "https://fixtures.podknot.example/atlas.xml"
        let server = try GPodderTestServer(
            mode: .standard,
            remoteEpisodeActions: [[
                "podcast": feedURL,
                "episode": "https://fixtures.podknot.example/atlas-004.mp3",
                "guid": "atlas-004",
                "action": "play",
                "timestamp": "2030-01-01T00:00:00Z",
                "position": 420,
                "started": 1,
                "total": 1400,
                "device": "server-device"
            ]],
            remoteSubscriptions: [
                feedURL,
                "https://fixtures.podknot.example/unavailable.xml"
            ]
        )
        defer { server.stop() }
        launch(scenario: "syncMerge")

        connect(to: server.url)
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 10))
        assertStandardConnection(server.orderedRequests, server: server)

        tab("Home").tap()
        let serverProgressEpisode = app.buttons.matching(
            NSPredicate(format: "identifier CONTAINS %@", ":atlas-004")
        ).matching(NSPredicate(format: "value CONTAINS %@", "played")).firstMatch
        XCTAssertTrue(serverProgressEpisode.waitForExistence(timeout: 10))

        let localOnlyEpisode = app.buttons.matching(
            NSPredicate(format: "identifier CONTAINS %@", ":local-only-001")
        ).firstMatch
        XCTAssertTrue(localOnlyEpisode.waitForExistence(timeout: 5))

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Second Bearings", in: queue).exists)
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).exists)

        let episodeActionRequests = server.orderedRequests.filter {
            $0.method == "GET" && $0.path == "/api/2/episodes/\(username).json"
        }
        XCTAssertTrue(episodeActionRequests.allSatisfy { $0.query?.contains("aggregated=true") != true })
        tab("Settings").tap()
        let downloads = app.buttons["settings.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 5))
        downloads.tap()
        XCTAssertTrue(app.staticTexts["Available offline"].waitForExistence(timeout: 5))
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
        XCTAssertFalse(app.descendants(matching: .any)["sync.configured"].exists)
        XCTAssertFalse(app.buttons["sync.disconnect"].exists)

        let requests = server.orderedRequests
        XCTAssertEqual(requests.map(\.method), ["GET", "POST"])
        XCTAssertEqual(requests.map(\.path), [
            "/index.php/apps/gpoddersync/subscriptions",
            "/api/2/auth/\(username)/login.json"
        ])
        XCTAssertEqual(requests.map(\.query), ["since=0", nil])
        let wrongAuthorization = "Basic \(Data("\(username):wrong-password".utf8).base64EncodedString())"
        XCTAssertTrue(requests.allSatisfy { $0.headers["authorization"] == wrongAuthorization })
        XCTAssertTrue(server.storedEpisodeActions.isEmpty)
    }

    @MainActor
    func testDisconnectRemovesRestoredAccountAndPreventsRelaunchSync() throws {
        let server = try GPodderTestServer(mode: .standard)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        connect(to: server.url)
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 10))
        assertStandardConnection(server.orderedRequests, server: server)

        launch(scenario: "alreadyFollowing", resetState: false)
        openGPodderSettings()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 10))
        let disconnect = app.buttons["sync.disconnect"]
        for _ in 0 ..< 5 where !disconnect.exists {
            app.swipeUp()
        }
        XCTAssertTrue(disconnect.exists)
        let requests = server.orderedRequests
        assertStandardConnection(requests, server: server)

        disconnect.tap()
        XCTAssertTrue(app.textFields["sync.serverURL"].waitForExistence(timeout: 5))

        launch(scenario: "alreadyFollowing", resetState: false)
        openGPodderSettings()
        XCTAssertTrue(app.textFields["sync.serverURL"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["sync.configured"].exists)
        let noTraffic = expectation(description: "no authenticated sync after disconnect")
        XCTAssertEqual(XCTWaiter.wait(for: [noTraffic], timeout: 1), .timedOut)
        XCTAssertTrue(server.storedEpisodeActions.isEmpty)
    }

    @MainActor
    private func connect(to serverURL: URL) {
        openGPodderSettings()
        fillCredentials(serverURL: serverURL, secret: password)
        let connect = app.buttons["sync.connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sync.repair"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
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
        let password = app.textFields["sync.secret"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.tap()
        server.typeText(serverURL.absoluteString)
        user.tap()
        user.typeText(username + "\n")
        typeText(secret + "\n", into: password)
    }

    @MainActor
    private func openPodcastDetail() {
        let libraryTab = tab("Library")
        XCTAssertTrue(libraryTab.isHittable)
        libraryTab.tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let podcast = app.cells.containing(.staticText, identifier: "Atlas Signals").firstMatch
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openEpisode() {
        let episode = app.buttons["First Coordinates"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
    }
    @MainActor
    private func queueEpisode(named title: String, in queue: XCUIElement) -> XCUIElement {
        queue.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title))
            .firstMatch
    }

    private func stressRemoteEpisodeActions() -> [[String: Any]] {
        var actions: [[String: Any]] = []
        actions.reserveCapacity(10_000)
        for feedNumber in 1 ... 20 {
            let feedID = String(format: "%02d", feedNumber)
            let podcastURL = "https://fixtures.podknot.example/stress-\(feedID).xml"
            for episodeNumber in 1 ... 500 {
                let guid = String(format: "stress-%02d-%03d", feedNumber, episodeNumber)
                let timestamp = 1_700_000_000 + (feedNumber - 1) * 500 + episodeNumber
                actions.append([
                    "podcast": podcastURL,
                    "episode": "https://fixtures.podknot.example/\(guid).mp3",
                    "guid": guid,
                    "action": "play",
                    "timestamp": timestamp,
                    "position": feedNumber == 20 && episodeNumber == 500 ? 1800 : 900,
                    "started": timestamp,
                    "total": 1800,
                    "device": "remote-stress-device"
                ])
            }
        }
        return actions
    }

    private func assertStandardConnection(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        XCTAssertGreaterThanOrEqual(requests.filter { $0.path == "/index.php/apps/gpoddersync/subscriptions" }.count, 1)
        XCTAssertGreaterThanOrEqual(requests.filter { $0.path == "/api/2/auth/\(username)/login.json" }.count, 1)
        XCTAssertGreaterThanOrEqual(requests.filter { $0.path == "/api/2/devices/\(username)/\(deviceID).json" }.count, 1)
        XCTAssertGreaterThanOrEqual(requests.filter { $0.path == "/subscriptions/\(username).json" && $0.method == "GET" }.count, 1)
        XCTAssertTrue(requests.contains { $0.path == "/api/2/episodes/\(username).json" && $0.method == "GET" })
        XCTAssertEqual(requests.first?.headers["authorization"], server.basicAuthorization)
    }


    private func assertStandardActionSync(_ requests: [GPodderTestRequest], server: GPodderTestServer) {
        XCTAssertTrue(requests.contains { $0.method == "POST" && $0.path == "/api/2/episodes/\(username).json" })
        XCTAssertTrue(requests.filter { $0.path == "/api/2/episodes/\(username).json" && $0.method == "GET" }
            .allSatisfy { $0.query?.contains("aggregated=true") != true })
        XCTAssertTrue(requests.allSatisfy { $0.headers["cookie"] == sessionCookie || $0.headers["authorization"] == server.basicAuthorization })
    }

}
