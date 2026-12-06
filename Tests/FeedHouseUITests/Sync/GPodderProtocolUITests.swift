import XCTest

/// The gPodder screens against a loopback server. Request payloads, cursors and merge rules live in the unit
/// suites (GPodderClientTests, GPodderSyncServiceTests, GPodderAccountSyncTests, LibraryStoreSyncTests); these keep
/// only what needs the running app: connecting from Settings, a playback boundary reaching the server, and the
/// interface staying responsive while a sync request is held.
final class GPodderProtocolUITests: FeedHouseUITestCase, @unchecked Sendable {
    override func setUp() {
        super.setUp()
        // Connecting, browsing, playing and syncing is a long journey; a shared CI runner takes about twice as long
        // as a laptop, which is more than the two-minute local default. 300 s is never stricter than the CI default
        // that scripts/validate.py passes (test_allowance()).
        executionTimeAllowance = 300
    }

    @MainActor
    func testLargeLibraryRelaunchMemory() {
        app.launchArguments.append("--feedhouse-sync-stress")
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
    func testNextcloudDetailPullAndQueuedPlaybackPost() throws {
        let server = try GPodderTestServer(mode: .nextcloud)
        defer { server.stop() }
        launch(scenario: "alreadyFollowing")

        connectGPodder(to: server.url)
        let isActionPull: @Sendable (GPodderTestRequest) -> Bool = {
            $0.method == "GET" && $0.path == "/index.php/apps/gpoddersync/episode_action"
        }
        // Connecting returns before the baseline exchange reaches the action pull.
        waitForRequest(on: server, where: isActionPull)
        let initialActionPull = try XCTUnwrap(server.orderedRequests.first(where: isActionPull))
        XCTAssertEqual(initialActionPull.query, "since=0")

        let requestCountBeforePodcastDetail = server.orderedRequests.count
        openPodcastDetail()
        XCTAssertEqual(server.orderedRequests.count, requestCountBeforePodcastDetail)
        openEpisode()

        let playCard = app.buttons["episode.play"]
        XCTAssertTrue(playCard.waitForExistence(timeout: 5))
        playCard.tap()
        let playPause = app.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        playPause.tap()

        // Pausing only queues the checkpoint; it uploads with the next exchange. Reaching Sync Now takes several
        // UI steps, so an upload on pausing would already be at the server: no timed wait for something not to happen.
        syncGPodderNow {
            XCTAssertNil(server.waitForAction(timeout: 0), "Pausing must not sync immediately")
        }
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
        connectGPodder(to: server.url)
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
        waitForRequest(on: server, after: previousRequests) {
            $0.method == "GET" && $0.path == "/index.php/apps/gpoddersync/subscriptions"
        }

        tab("Library").tap()
        XCTAssertTrue(tab("Library").isSelected)
        let control = app.buttons["player.mini.playPause"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let originalLabel = control.label
        control.tap()
        let toggled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", originalLabel), object: control
        )
        XCTAssertEqual(XCTWaiter.wait(for: [toggled], timeout: 5), .completed)
        tab("Home").tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openPodcastDetail() {
        openLibraryPodcast()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openEpisode() {
        let episode = app.buttons["First Coordinates"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
    }
}
