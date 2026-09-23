import XCTest

final class PlaybackSpeedUITests: PodKnotUITestCase {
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
        XCTAssertFalse(dial.exists)
        XCTAssertEqual(speed.value as? String, "0.8×")

        speed.tap()
        XCTAssertTrue(app.menuItems["0.8×"].waitForExistence(timeout: 5))
        let hint = app.staticTexts["Hold the speed number on the player for precise control"]
        XCTAssertTrue(hint.exists)
        XCTAssertFalse(app.menuItems["1×"].exists)
        XCTAssertTrue(app.menuItems["1.25×"].exists)
        app.menuItems["1.25×"].tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 5))
        XCTAssertEqual(speed.value as? String, "1.25×")
        speed.tap()
        XCTAssertFalse(app.menuItems["0.8×"].exists)
        XCTAssertTrue(app.menuItems["1×"].waitForExistence(timeout: 5))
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

        XCTAssertTrue(speed.isHittable)
        XCTAssertEqual(speed.value as? String, "1.3×")
        XCTAssertFalse(app.descendants(matching: .any)["player.speedDial"].exists)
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
        XCTAssertEqual(speed.value as? String, "1×")

        center.press(
            forDuration: 0.6,
            thenDragTo: center.withOffset(CGVector(dx: 280, dy: 88)),
            withVelocity: .fast,
            thenHoldForDuration: 0.9
        )
        let acceleratedRate = Double((speed.value as? String ?? "").dropLast()) ?? 0
        XCTAssertGreaterThanOrEqual(acceleratedRate, 1.3)
        XCTAssertTrue(speed.isHittable)
        XCTAssertFalse(app.descendants(matching: .any)["player.speedDial"].exists)
    }
}
