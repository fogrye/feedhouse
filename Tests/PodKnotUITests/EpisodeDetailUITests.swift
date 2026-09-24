import XCTest

// swiftlint:disable file_length

// swiftlint:disable:next type_body_length
final class EpisodeDetailUITests: PodKnotUITestCase {
    @MainActor
    func testBaselineEpisodeDetail() {
        launch(scenario: "populated")
        openEpisode(named: "First Coordinates")
        let primaryAction = app.buttons["episode.play"]
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 5))

        let about = app.staticTexts["ABOUT THIS EPISODE"]
        scrollToHittable(about)

        let unavailable = app.descendants(matching: .any)["episode.noChapters"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertEqual(unavailable.label, "Chapters and transcript aren’t available for this episode.")

        let renderedNotes = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "episode.notes", "first dispatch")
        ).firstMatch
        XCTAssertTrue(renderedNotes.waitForExistence(timeout: 5))
        let collapsedHeight = renderedNotes.frame.height
        renderedNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.12)).tap()
        let showLess = app.buttons["Show less"]
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        let expandedNotes = app.staticTexts["episode.notes"]
        XCTAssertGreaterThan(expandedNotes.frame.height, collapsedHeight)
        renderedNotes.coordinate(withNormalizedOffset: CGVector(dx: 1.02, dy: 0.18)).tap()

        let showMore = app.buttons["Show more"]
        XCTAssertTrue(showMore.waitForExistence(timeout: 5))
        showMore.tap()
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        let fieldNotes = app.links["Atlas field notes"]
        scrollToHittable(fieldNotes)
        fieldNotes.tap()
        app.activate()
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        XCTAssertTrue(fieldNotes.isHittable)
        scrollToHittable(unavailable)

        XCTAssertFalse(app.staticTexts["Episode Website"].exists)

        launch(scenario: "populated")
        openLibraryEpisode(named: "Second Bearings")
        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.value as? String, "24 min")
        play.tap()
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.label.contains("Second Bearings"))
    }

    @MainActor
    func testEpisodeInfoDecodesEscapedEntitiesInsideWrappingParagraph() {
        app.launchArguments.append("--podknot-episode-wrapped-entities")
        launch(scenario: "populated")
        openEpisode(named: "First Coordinates")

        let notes = app.staticTexts["episode.notes"]
        scrollToHittable(notes)
        XCTAssertTrue(notes.label.contains("Stories about our lives and yours."))
        XCTAssertFalse(notes.label.contains("&nbsp;"))
        XCTAssertTrue(app.links["field notes"].exists)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Episode info decodes wrapped HTML entities"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testEpisodePlaybackCardShowsRemainingTimeAndPauseState() {
        launch(scenario: "playerPaused")
        openEpisode(named: "First Coordinates")

        let card = app.buttons["episode.play"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.value as? String, "21 min left")
        XCTAssertEqual(card.label, "Resume Episode")
        let pausedCapture = XCTAttachment(screenshot: app.screenshot())
        pausedCapture.name = "Episode playback card paused"
        pausedCapture.lifetime = .keepAlways
        add(pausedCapture)

        card.tap()
        XCTAssertEqual(app.buttons["player.mini.playPause"].label, "Pause")
        XCTAssertEqual(card.value as? String, "21 min left")
        XCTAssertEqual(card.label, "Pause Episode")
        let playingCapture = XCTAttachment(screenshot: app.screenshot())
        playingCapture.name = "Episode playback card playing"
        playingCapture.lifetime = .keepAlways
        add(playingCapture)

        card.tap()
        XCTAssertEqual(app.buttons["player.mini.playPause"].label, "Play")
        XCTAssertEqual(card.value as? String, "21 min left")
        XCTAssertEqual(card.label, "Resume Episode")
    }

    @MainActor
    func testEpisodePlaybackCardShowsFullDurationAfterMarkingPlayed() {
        launch(scenario: "playerPaused")
        openEpisode(named: "First Coordinates")

        app.buttons["episode.more"].tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        let card = app.buttons["episode.play"]
        XCTAssertEqual(card.value as? String, "33 min")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Episode playback card played"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testUnplayedEpisodeCard() {
        launch(scenario: "playerPaused")
        openLibraryEpisode(named: "Second Bearings")

        let card = app.buttons["episode.play"]
        XCTAssertEqual(card.value as? String, "24 min")
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Episode playback card unplayed"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testEpisodeMoreChangesUpNextAndPlayedState() {
        launch(scenario: "alreadyFollowing")
        openLibraryEpisode(named: "First Coordinates")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let addToUpNext = app.buttons["episode.addToUpNext"]
        XCTAssertTrue(addToUpNext.waitForExistence(timeout: 5))
        addToUpNext.tap()

        more.tap()
        XCTAssertTrue(app.buttons["episode.removeFromUpNext"].waitForExistence(timeout: 5))

        launch(scenario: "alreadyFollowing")
        openLibraryEpisode(named: "First Coordinates")
        let refreshedMore = app.buttons["episode.more"]
        XCTAssertTrue(refreshedMore.waitForExistence(timeout: 5))
        refreshedMore.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()
        let replay = app.buttons["episode.play"]
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        XCTAssertEqual(replay.value as? String, "33 min")

        let episodeInfo = app.navigationBars.firstMatch
        let back = episodeInfo.buttons["BackButton"].exists
            ? episodeInfo.buttons["BackButton"]
            : episodeInfo.buttons.firstMatch
        back.tap()
        let rowReplay = app.buttons["Replay First Coordinates"]
        XCTAssertTrue(rowReplay.waitForExistence(timeout: 5))
        rowReplay.tap()
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testLongEpisodeTitleUsesFullWidthHeader() {
        app.launchArguments.append("--podknot-player-long-title")
        launch(scenario: "populated")

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()

        let expectedTitle =
            "First Coordinates — an intentionally long fixture title that verifies the bottom player " +
            "remains usable when episode metadata exceeds the accessory's available width"
        let title = app.staticTexts["episode.detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, expectedTitle)
        XCTAssertGreaterThan(title.frame.height, 60)
        XCTAssertTrue(app.frame.contains(title.frame))

        let primaryAction = app.buttons["episode.play"]
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 5))
        XCTAssertLessThan(title.frame.maxY, primaryAction.frame.minY)
    }

    @MainActor
    func testEpisodeDetailShowsChaptersAtCurrentPlaybackPosition() {
        app.launchArguments.append("--podknot-long-chapter-times")
        app.launchArguments.append("--podknot-long-chapter-title")
        app.launchArguments.append("--podknot-hours-duration")
        launch(scenario: "playerChapters")
        openEpisode(named: "First Coordinates")
        XCTAssertFalse(app.navigationBars.firstMatch.staticTexts["Episode Info"].exists)

        let resume = app.buttons["episode.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))

        let chapters = app.staticTexts["CHAPTERS"]
        scrollToHittable(chapters)
        for index in 0 ..< 6 {
            XCTAssertTrue(app.descendants(matching: .any)["episode.chapter.\(index)"].waitForExistence(timeout: 5))
        }

        let activeChapter = app.descendants(matching: .any)["episode.chapter.2"]
        scrollToHittable(activeChapter)
        XCTAssertTrue(activeChapter.label.contains("10:50"))
        XCTAssertTrue(activeChapter.label.contains("Forest signals"))
        XCTAssertEqual(activeChapter.value as? String, "Playing")
        XCTAssertFalse(activeChapter.label.contains("Playing"))
        XCTAssertFalse(app.staticTexts["Playing"].exists)
        let activeAppearance = XCTAttachment(screenshot: app.screenshot())
        activeAppearance.name = "Episode Info active chapter without visible Playing text"
        activeAppearance.lifetime = .keepAlways
        add(activeAppearance)

        let oneHourChapter = app.descendants(matching: .any)["episode.chapter.4"]
        scrollToHittable(oneHourChapter)
        XCTAssertTrue(oneHourChapter.label.contains("1:11:11"))

        let tenHourChapter = app.descendants(matching: .any)["episode.chapter.5"]
        scrollToHittable(tenHourChapter)
        XCTAssertTrue(tenHourChapter.label.contains("10:11:00"))
        XCTAssertTrue(tenHourChapter.label.contains("Closing notes on the quiet signals we followed"))
        XCTAssertGreaterThan(tenHourChapter.frame.height, 60)
        XCTAssertLessThanOrEqual(tenHourChapter.frame.height, activeChapter.frame.height * 2)

        let nextChapter = app.descendants(matching: .any)["episode.chapter.3"]
        scrollToHittable(nextChapter)
        nextChapter.tap()
        let chapterSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Playing"),
            object: nextChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chapterSelected], timeout: 5), .completed)
        XCTAssertNotEqual(activeChapter.value as? String, "Playing")
    }

    @MainActor
    func testMarkPlayedSendsPlayActionToLoggedInServer() throws {
        let server = try GPodderTestServer()
        defer { server.stop() }
        launch(
            scenario: "alreadyFollowing",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        guard let initialRequest = server.waitForRequest(timeout: 5) else {
            return XCTFail("Expected the logged-in app to contact the server")
        }
        XCTAssertEqual(initialRequest.method, "GET")
        openEpisode(named: "First Coordinates")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        guard let request = server.waitForAction(timeout: 10) else {
            return XCTFail("Expected an episode action request; received \(server.requestPaths)")
        }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/index.php/apps/gpoddersync/episode_action/create")
        XCTAssertEqual(request.headers["authorization"], server.basicAuthorization)
        let actions = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [[String: Any]])
        XCTAssertEqual(actions.count, 1)
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(action["podcast"] as? String, "https://fixtures.podknot.example/atlas.xml")
        XCTAssertEqual(action["episode"] as? String, "https://fixtures.podknot.example/atlas-001.mp3")
        XCTAssertEqual(action["guid"] as? String, "atlas-001")
        XCTAssertEqual(action["action"] as? String, "play")
        XCTAssertEqual(action["position"] as? Int, 1_979)
        XCTAssertEqual(action["started"] as? Int, 0)
        XCTAssertEqual(action["total"] as? Int, 1_979)
        XCTAssertEqual(action["device"] as? String, "podknot-ui-test-device")
        XCTAssertEqual(server.storedEpisodeActions.count, 1)
        let storedAction = try XCTUnwrap(server.storedEpisodeActions.first)
        XCTAssertTrue(NSDictionary(dictionary: storedAction).isEqual(to: action))
    }
    @MainActor
    func testPartialPlaybackPositionUploadsToServer() throws {
        let server = try GPodderTestServer()
        defer { server.stop() }
        launch(
            scenario: "playerPaused",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        XCTAssertNotNil(server.waitForRequest(timeout: 5))

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        progress.adjust(toNormalizedSliderPosition: 0.5)
        let sliderValue = try XCTUnwrap(progress.value as? String)
        let expectedPosition = try positionSeconds(from: sliderValue)
        XCTAssertTrue((1 ..< 1_979).contains(expectedPosition))

        let request = try XCTUnwrap(server.waitForAction(timeout: 10))
        let actions = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [[String: Any]])
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(action["guid"] as? String, "atlas-001")
        XCTAssertEqual(action["action"] as? String, "play")
        XCTAssertEqual(action["position"] as? Int, expectedPosition)
        XCTAssertEqual(action["total"] as? Int, 1_979)
    }

    @MainActor
    func testRemotePartialPositionIsAppliedToPlayer() throws {
        let server = try GPodderTestServer(remoteEpisodeActions: [
            Self.remotePlaybackAction(position: 777, timestamp: 1)
        ])
        defer { server.stop() }
        launch(
            scenario: "playerPaused",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let applied = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "12:57 of 32:59"),
            object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed)
    }

    @MainActor
    func testBackgroundSnapshotUploadsLatestPositionAfterRelaunch() throws {
        let server = try GPodderTestServer()
        defer { server.stop() }
        let serverEnvironment = ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        launch(
            scenario: "playerPaused",
            environment: serverEnvironment.merging(["PODKNOT_UI_BACKGROUND_POSITION": "1111"]) { _, new in new }
        )
        XCTAssertNotNil(server.waitForRequest(timeout: 5))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        launch(scenario: "playerPaused", resetState: false, environment: serverEnvironment)
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "18:31 of 32:59"),
            object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)

        let request = try XCTUnwrap(server.waitForAction(timeout: 10))
        let actions = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [[String: Any]])
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(action["guid"] as? String, "atlas-001")
        XCTAssertEqual(action["action"] as? String, "play")
        XCTAssertEqual(action["position"] as? Int, 1_111)
        XCTAssertEqual(action["total"] as? Int, 1_979)
    }

    @MainActor
    func testRemotePlaybackStateIsAppliedFromServer() throws {
        let played = Self.remotePlaybackAction(position: 1_979, timestamp: 1)
        let server = try GPodderTestServer(
            remoteEpisodeActions: [played],
            remoteSubscriptions: ["https://fixtures.podknot.example/atlas.xml"]
        )
        defer { server.stop() }
        let environment = ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]

        launch(scenario: "alreadyFollowing", environment: environment)
        openLibraryEpisode(named: "First Coordinates")
        assertPlayedMenuState(true)

        try server.setRemoteEpisodeActions([
            played,
            Self.remotePlaybackAction(position: 0, timestamp: 2)
        ])
        launch(scenario: "alreadyFollowing", resetState: false, environment: environment)
        openLibraryEpisode(named: "First Coordinates")
        assertPlayedMenuState(false)
    }

    @MainActor
    func testMarkUnplayedSendsNextcloudCompatibleReset() throws {
        let server = try GPodderTestServer(
            remoteEpisodeActions: [Self.remotePlaybackAction(position: 1_979, timestamp: 1)],
            remoteSubscriptions: ["https://fixtures.podknot.example/atlas.xml"]
        )
        defer { server.stop() }
        launch(
            scenario: "alreadyFollowing",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        openLibraryEpisode(named: "First Coordinates")
        XCTAssertEqual(app.buttons["episode.play"].value as? String, "33 min")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markUnplayed = app.buttons["episode.markUnplayed"]
        XCTAssertTrue(markUnplayed.waitForExistence(timeout: 5))
        markUnplayed.tap()

        let request = try XCTUnwrap(server.waitForAction(timeout: 10))
        let actions = try XCTUnwrap(try JSONSerialization.jsonObject(with: request.body) as? [[String: Any]])
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(action["guid"] as? String, "atlas-001")
        XCTAssertEqual(action["action"] as? String, "play")
        XCTAssertEqual(action["position"] as? Int, 0)
        XCTAssertEqual(action["started"] as? Int, 0)
        XCTAssertEqual(action["total"] as? Int, 1_979)
        XCTAssertEqual(server.storedEpisodeActions.count, 1)
        let storedAction = try XCTUnwrap(server.storedEpisodeActions.first)
        XCTAssertTrue(NSDictionary(dictionary: storedAction).isEqual(to: action))
    }

    @MainActor
    func testFailedPlayedUploadRetriesWithoutChangingAction() throws {
        let server = try GPodderTestServer(actionPostFailures: [500])
        defer { server.stop() }
        launch(
            scenario: "alreadyFollowing",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        openEpisode(named: "First Coordinates")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()
        let failedRequest = try XCTUnwrap(server.waitForAction(timeout: 10))
        XCTAssertTrue(server.storedEpisodeActions.isEmpty)

        tab("Settings").tap()
        let gPodder = app.buttons["settings.sync.gpodder"]
        XCTAssertTrue(gPodder.waitForExistence(timeout: 5))
        gPodder.tap()
        let failedStatus = app.descendants(matching: .any)["sync.failed"]
        XCTAssertTrue(failedStatus.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["gPodder Sync"].waitForExistence(timeout: 1))
        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"),
            object: syncNow
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        syncNow.tap()

        let retriedRequest = try XCTUnwrap(server.waitForAction(timeout: 10))
        XCTAssertEqual(retriedRequest.path, failedRequest.path)
        XCTAssertEqual(retriedRequest.headers["authorization"], failedRequest.headers["authorization"])
        let failedActions = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: failedRequest.body) as? [[String: Any]]
        )
        let retriedActions = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: retriedRequest.body) as? [[String: Any]]
        )
        XCTAssertEqual(failedActions.count, retriedActions.count)
        XCTAssertTrue(NSDictionary(dictionary: failedActions[0]).isEqual(to: retriedActions[0]))
        XCTAssertEqual(server.storedEpisodeActions.count, 1)
        XCTAssertTrue(NSDictionary(dictionary: server.storedEpisodeActions[0]).isEqual(to: retriedActions[0]))
        XCTAssertTrue(app.descendants(matching: .any)["sync.connected"].waitForExistence(timeout: 5))
    }

    private func positionSeconds(from sliderValue: String) throws -> Int {
        let clock = try XCTUnwrap(sliderValue.split(separator: " ").first)
        let fields = clock.split(separator: ":")
        guard fields.count == 2,
              let minutes = Int(fields[0]),
              let seconds = Int(fields[1])
        else {
            XCTFail("Unexpected playback position: \(sliderValue)")
            return -1
        }
        return minutes * 60 + seconds
    }

    private static func remotePlaybackAction(position: Int, timestamp: Int) -> [String: Any] {
        [
            "podcast": "https://fixtures.podknot.example/atlas.xml",
            "episode": "https://fixtures.podknot.example/atlas-001.mp3",
            "guid": "atlas-001",
            "action": "play",
            "timestamp": timestamp,
            "position": position,
            "started": 0,
            "total": 1_979,
            "device": "remote-device"
        ]
    }

    @MainActor
    private func openLibraryEpisode(named title: String) {
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        let episode = app.buttons[title]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func assertPlayedMenuState(_ played: Bool) {
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.buttons[played ? "episode.markUnplayed" : "episode.markPlayed"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openEpisode(named title: String) {
        let guid: String
        switch title {
        case "First Coordinates":
            guid = "atlas-001"
        case "Second Bearings":
            guid = "atlas-002"
        default:
            XCTFail("Unknown fixture episode \(title)")
            return
        }

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":\(guid)")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func scrollToHittable(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))

        let detail = app.scrollViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        for _ in 0 ..< 5 where !element.isHittable {
            detail.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

}
// swiftlint:enable file_length
