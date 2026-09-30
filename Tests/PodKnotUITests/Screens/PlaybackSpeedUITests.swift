import XCTest

final class PlaybackSpeedUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testHoldAdjustsSpeedAndNativeMenuReplacesNearestPreset() {
        launch(scenario: "playerPaused")
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !speed.isHittable { player.swipeUp() }
        XCTAssertTrue(speed.isHittable)
        XCTAssertEqual(speed.value as? String, "1×")

        let center = speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.6, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -88)))

        let dial = app.descendants(matching: .any)["player.speedDial"]
        XCTAssertTrue(dial.waitForNonExistence(timeout: 2))
        XCTAssertTrue(speed.waitForExistence(timeout: 2))
        XCTAssertEqual(speed.value as? String, "0.8×")

        speed.tap()
        XCTAssertTrue(app.menuItems["0.8×"].waitForExistence(timeout: 5))
        let hint = app.staticTexts["Hold the speed number on the player for precise control"]
        XCTAssertTrue(hint.exists)
        XCTAssertFalse(app.menuItems["1×"].exists)
        XCTAssertTrue(app.menuItems["1.25×"].exists)
        app.menuItems["0.8×"].tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "1×")
        speed.tap()
        XCTAssertFalse(app.menuItems["0.8×"].exists)
        XCTAssertTrue(app.menuItems["1×"].waitForExistence(timeout: 5))
        app.menuItems["1.25×"].tap()
        XCTAssertEqual(speed.value as? String, "1.25×")

        center.press(forDuration: 0.6, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -88)))
        XCTAssertEqual(speed.value as? String, "1.05×")
        app.buttons["player.grabber"].tap()
        tab("Settings").tap()
        // The dialled speed lasts for this episode only; the default for new episodes is unchanged.
        let setting = app.descendants(matching: .any)["settings.rate"]
        XCTAssertTrue(setting.waitForExistence(timeout: 5))
        XCTAssertTrue(setting.label.contains("1×"))
        setting.tap()
        XCTAssertTrue(app.buttons["1.5×"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["1.05×"].exists)
    }

    @MainActor
    func testOutsideTapDismissesSpeedMenuWithoutOpeningEpisodeOrPlaying() {
        launch(scenario: "playerPaused")
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()
        let player = app.descendants(matching: .any)["player.nowPlaying"]
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !speed.isHittable { player.swipeUp() }
        XCTAssertTrue(speed.isHittable)
        let playPause = app.buttons["player.playPause"]
        XCTAssertEqual(playPause.label, "Play")

        speed.tap()
        XCTAssertTrue(app.menuItems["1×"].waitForExistence(timeout: 5))
        app.buttons["player.episodeTitle"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.menuItems["1×"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["episode.detail.title"].exists)
        XCTAssertTrue(speed.isHittable)

        speed.tap()
        XCTAssertTrue(app.menuItems["1×"].waitForExistence(timeout: 5))
        playPause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.menuItems["1×"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Play")
        XCTAssertEqual(speed.value as? String, "1×")

        playPause.tap()
        XCTAssertEqual(playPause.label, "Pause")
    }

    @MainActor
    func testDraggingSpeedDownDoesNotDismissPlayer() {
        launch(scenario: "playerPaused")
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !speed.isHittable { player.swipeUp() }

        let center = speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.6, thenDragTo: center.withOffset(CGVector(dx: 0, dy: 88)))

        XCTAssertTrue(speed.waitForExistence(timeout: 2))
        XCTAssertTrue(speed.isHittable)
        XCTAssertEqual(speed.value as? String, "1.3×")
        XCTAssertTrue(app.descendants(matching: .any)["player.speedDial"].waitForNonExistence(timeout: 2))
    }

    @MainActor
    func testHorizontalStagesScaleDragWithoutMovingAtRest() {
        launch(scenario: "playerPaused")
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        let speed = app.buttons["player.speed"]
        XCTAssertTrue(speed.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !speed.isHittable { player.swipeUp() }

        let center = speed.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(
            forDuration: 0.6,
            thenDragTo: center.withOffset(CGVector(dx: 280, dy: 0)),
            withVelocity: .fast,
            thenHoldForDuration: 1.2
        )
        XCTAssertTrue(speed.waitForExistence(timeout: 2))
        XCTAssertEqual(speed.value as? String, "1×")

        center.press(
            forDuration: 0.6,
            thenDragTo: center.withOffset(CGVector(dx: 280, dy: 88)),
            withVelocity: .fast,
            thenHoldForDuration: 0.9
        )
        XCTAssertTrue(speed.waitForExistence(timeout: 2))
        let acceleratedRate = Double((speed.value as? String ?? "").dropLast()) ?? 0
        XCTAssertGreaterThanOrEqual(acceleratedRate, 1.3)
        XCTAssertTrue(speed.isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["player.speedDial"].waitForNonExistence(timeout: 2))
    }
}
