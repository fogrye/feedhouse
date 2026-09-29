import XCTest

final class WatchJourneysUITests: XCTestCase, @unchecked Sendable {
    @MainActor private let app = XCUIApplication()

    @MainActor
    func testDownloadAndOfflinePlaybackWithoutPhone() {
        launch()
        tap("watch.episode.river-trail")
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled, "Online episodes stream without a download")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.ready"].waitForExistence(timeout: 20))
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.forward")
        tap("watch.player.toggle")
        assertPlaying(false)
        let saved = elapsed()
        XCTAssertGreaterThanOrEqual(saved, 30)

        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        XCTAssertEqual(app.buttons["watch.player.title"].label, "Following the river trail")
        XCTAssertEqual(elapsed(), saved, accuracy: 2)
        tap("watch.player.toggle")
        assertPlaying(true)
        waitForElapsed(atLeast: saved + 2)
        screenshot("Independent offline playback")
    }

    @MainActor
    func testBackwardSeekAndPausedPositionSurviveRelaunch() {
        launch()
        tap("watch.nowPlaying")
        assertPlaying(false)
        XCTAssertEqual(elapsed(), 30, accuracy: 1)
        tap("watch.player.toggle")
        assertPlaying(true)
        waitForElapsed(atLeast: 32)
        tap("watch.player.toggle")
        assertPlaying(false)
        let before = elapsed()
        tap("watch.player.backward")
        waitForElapsed(below: before - 10)
        let saved = elapsed()
        XCTAssertEqual(saved, max(0, before - 15), accuracy: 2)

        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        assertPlaying(false)
        XCTAssertEqual(elapsed(), saved, accuracy: 2)
        screenshot("Restored backward seek")
    }

    @MainActor
    func testDigitalCrownKeepsPlaybackActionsFixed() {
        launch()
        tap("watch.nowPlaying")
        tap("watch.player.toggle")
        assertPlaying(true)
        let toggle = app.buttons["watch.player.toggle"]
        let before = toggle.frame
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.5)
        XCTAssertEqual(toggle.frame, before)
        XCTAssertTrue(app.buttons["watch.player.backward"].isHittable)
        XCTAssertTrue(app.buttons["watch.player.forward"].isHittable)
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        XCTAssertEqual(toggle.frame, before)
        screenshot("Fixed player with Crown volume")
        let title = app.buttons["watch.player.title"]
        XCTAssertGreaterThanOrEqual(title.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(title.frame.maxX, app.frame.maxX)
        title.tap()
        XCTAssertTrue(app.buttons["watch.episode.play"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testPlayedAndUnplayedStatePersist() {
        launch()
        tap("watch.episode.forest-remembers")
        tap("watch.episode.played")
        XCTAssertEqual(app.buttons["watch.episode.played"].label, "Mark Unplayed")
        launch(reset: false)
        openForestFromLibrary()
        let action = app.buttons["watch.episode.played"]
        scrollTo(action)
        XCTAssertEqual(action.label, "Mark Unplayed")
        action.tap()
        XCTAssertEqual(action.label, "Mark Played")
        launch(reset: false)
        openForestFromLibrary()
        scrollTo(app.buttons["watch.episode.played"])
        XCTAssertEqual(app.buttons["watch.episode.played"].label, "Mark Played")
    }

    @MainActor
    func testRemovingDownloadDisablesLocalPlaybackAndPersists() {
        launch()
        tap("watch.episode.forest-remembers")
        tap("watch.download.remove")
        let confirm = app.tables.buttons["Remove Download"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["watch.download.start"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled)
        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.episode.forest-remembers")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.error"].waitForExistence(timeout: 15))
        tap("watch.episode.play")
        XCTAssertTrue(app.staticTexts["Not on this Watch"].waitForExistence(timeout: 10))
        screenshot("Offline download recovery")
        tap("watch.issue.showDownloads")
        // On Watch keeps the failed attempt visible so it can be retried.
        XCTAssertTrue(app.buttons["watch.episode.forest-remembers"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Not on this Watch"].exists)
    }

    @MainActor
    func testDownloadFailureCanRetryWithoutLosingLibrary() {
        launch(flags: ["--watch-download-failure"])
        tap("watch.episode.river-trail")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.error"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled)
        launch(reset: false)
        tap("watch.episode.river-trail")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.ready"].waitForExistence(timeout: 20))
        tap("watch.episode.play")
        assertPlaying(true)
        XCTAssertEqual(app.buttons["watch.player.title"].label, "Following the river trail")
        waitForElapsed(atLeast: 2)
    }

    @MainActor
    func testOfflineControlsPlayDownloadedEpisodeWithoutDestinationChoice() {
        launch(flags: ["--watch-offline"])
        XCTAssertFalse(app.buttons["watch.destination"].exists)
        tap("watch.nowPlaying")
        XCTAssertFalse(app.buttons["watch.destination.phone"].exists)
        XCTAssertFalse(app.buttons["watch.destination.watch"].exists)
        assertPlaying(false)
        XCTAssertEqual(elapsed(), 30, accuracy: 1)
        tap("watch.player.toggle")
        assertPlaying(true)
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.player.output"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["watch.options.route.phone"].exists)
        screenshot("Local playback without phone")
    }

    @MainActor
    func testReachablePhoneTakesPlaybackWithoutWatchDownloadThenOfflineUsesWatch() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.episode.river-trail")
        XCTAssertFalse(app.staticTexts["watch.download.ready"].exists)
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled)
        tap("watch.episode.play")
        XCTAssertEqual(app.buttons["watch.player.title"].label, "Following the river trail")
        assertPlaying(true)
        let initial = elapsed()
        tap("watch.player.forward")
        XCTAssertEqual(elapsed(), initial + 30, accuracy: 1)
        tap("watch.player.backward")
        XCTAssertEqual(elapsed(), initial + 15, accuracy: 1)
        tap("watch.player.toggle")
        assertPlaying(false)
        XCTAssertFalse(app.buttons["watch.destination.phone"].exists)
        tap("watch.player.options")
        XCTAssertTrue(app.descendants(matching: .any)["watch.options.route.phone"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["watch.player.output"].exists)
        tap("watch.options.upNext")
        tap("watch.phone.episode.forest-remembers")
        XCTAssertEqual(app.buttons["watch.player.title"].label, "What the forest remembers")
        assertPlaying(true)
        screenshot("Phone playback without destination selection")

        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        XCTAssertEqual(app.buttons["watch.player.title"].label, "What the forest remembers")
        assertPlaying(false)
        XCTAssertEqual(elapsed(), 30, accuracy: 1)
        tap("watch.player.toggle")
        assertPlaying(true)
        screenshot("Watch playback without phone")
    }

    @MainActor
    func testStreamsEpisodeWithoutDownloadWhenOnline() {
        launch()
        tap("watch.episode.river-trail")
        XCTAssertFalse(app.staticTexts["watch.download.ready"].exists)
        tap("watch.episode.play")
        assertPlaying(true)
        XCTAssertEqual(app.buttons["watch.player.title"].label, "Following the river trail")
        waitForElapsed(atLeast: 2)
        screenshot("Streaming without a download")
    }

    @MainActor
    func testMissingAudioRouteExplainsAndRecoversThroughChooseDevice() {
        launch(flags: ["--watch-no-audio-route"])
        tap("watch.nowPlaying")
        tap("watch.player.toggle")
        XCTAssertTrue(app.staticTexts["Connect headphones"].waitForExistence(timeout: 10))
        screenshot("Headphones required")
        tap("watch.issue.chooseDevice")
        assertPlaying(true)
    }

    @MainActor
    func testPlaybackSpeedAppliesAndPersistsOnWatch() {
        launch()
        tap("watch.nowPlaying")
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains("1× · Normal"))
        tap("watch.options.speed")
        let picker = app.descendants(matching: .any)["watch.speed.picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "1×")
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
        XCTAssertEqual(picker.value as? String, "1.25×")
        screenshot("Playback speed picker")
        tap("watch.speed.done")
        XCTAssertTrue(app.buttons["watch.options.speed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains("1.25×"))

        launch(reset: false)
        tap("watch.nowPlaying")
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains("1.25×"))
    }

    @MainActor
    func testPlaybackSpeedCommandsReachableIPhone() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.nowPlaying")
        tap("watch.player.options")
        tap("watch.options.speed")
        let picker = app.descendants(matching: .any)["watch.speed.picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        XCTAssertEqual(picker.value as? String, "0.75×")
        tap("watch.speed.done")
        XCTAssertTrue(app.buttons["watch.options.speed"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains("0.75×"))
    }

    @MainActor
    func testNowPlayingHiddenUntilASessionExists() {
        launch(scenario: "empty", expectsSession: false)
        XCTAssertTrue(app.staticTexts["Your podcasts, here"].exists)
        XCTAssertFalse(app.buttons["watch.nowPlaying"].exists)
    }

    @MainActor
    private func launch(scenario: String = "library", reset: Bool = true, flags: [String] = [],
                        expectsSession: Bool = true) {
        continueAfterFailure = false
        app.terminate()
        app.launchArguments = ["--watch-ui-testing", "--watch-fixture", scenario] + flags
        if reset { app.launchArguments.append("--watch-reset") }
        app.launch()
        let ready = expectsSession ? app.buttons["watch.nowPlaying"] : app.buttons["watch.library"]
        XCTAssertTrue(ready.waitForExistence(timeout: 25), app.debugDescription)
    }

    @MainActor
    private func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.buttons.matching(identifier: id).firstMatch
        scrollTo(element)
        XCTAssertTrue(element.exists, "Missing \(id): \(app.debugDescription)", file: file, line: line)
        XCTAssertTrue(element.isEnabled, "Disabled \(id)", file: file, line: line)
        element.tap()
    }

    @MainActor
    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<10 {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.maxY < 60 { app.swipeDown() }
            else { app.swipeUp() }
        }
    }

    @MainActor
    private func openForestFromLibrary() {
        tap("watch.library")
        tap("watch.podcast.Field Atlas")
        tap("watch.episode.forest-remembers")
    }

    @MainActor
    private func assertPlaying(_ playing: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.buttons["watch.player.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), file: file, line: line)
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", playing ? "Playing" : "Paused"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 10), .completed, file: file, line: line)
    }

    @MainActor
    private func elapsed() -> Double {
        let element = app.descendants(matching: .any)["watch.player.progress"]
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        return Double(element.value as? String ?? "") ?? -1
    }

    @MainActor
    private func waitForElapsed(atLeast value: Double) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in elapsed() >= value }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 12), .completed)
    }

    @MainActor
    private func waitForElapsed(below value: Double) {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in elapsed() < value }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [condition], timeout: 8), .completed)
    }

    @MainActor
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
