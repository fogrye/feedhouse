import XCTest

final class QueueUITests: PodKnotUITestCase {
    @MainActor
    func testQueueTabAndPlayerQueueSurfaceUseSameProjection() {
        launch(scenario: "populated")

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        let playerQueue = app.buttons["player.queue"]
        reveal(playerQueue, in: player)
        playerQueue.tap()

        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Up Next"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 episodes queued"].waitForExistence(timeout: 5))
        XCTAssertTrue(episode(named: "First Coordinates").exists)
        XCTAssertTrue(episode(named: "Second Bearings").exists)
        let third = episode(named: "Third Horizon")
        reveal(third, in: queue)

        let close = app.buttons["queue.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(queue.waitForNonExistence(timeout: 5))
        dismiss(player)

        tab("Up Next").tap()
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Up Next"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 episodes queued"].exists)
        XCTAssertTrue(episode(named: "First Coordinates").exists)
        XCTAssertTrue(episode(named: "Second Bearings").exists)
        reveal(third, in: queue)
    }

    @MainActor
    func testClearQueueRequiresConfirmationAndKeepsCurrentEpisode() {
        launch(scenario: "populated")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["2 episodes queued"].waitForExistence(timeout: 5))
        let clear = app.buttons["queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()

        let confirm = app.buttons.matching(identifier: "queue.clear.confirm").firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.staticTexts["0 episodes queued"].waitForExistence(timeout: 5))
        XCTAssertTrue(episode(named: "First Coordinates").waitForExistence(timeout: 5))
        XCTAssertFalse(episode(named: "Second Bearings").exists)
        XCTAssertFalse(episode(named: "Third Horizon").exists)
    }

    @MainActor
    private func episode(named title: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title))
            .firstMatch
    }

    @MainActor
    private func reveal(_ control: XCUIElement, in scrollable: XCUIElement) {
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 {
            if control.isHittable {
                return
            }
            scrollable.swipeUp()
        }
        XCTAssertTrue(control.isHittable)
    }

    @MainActor
    private func dismiss(_ player: XCUIElement) {
        let minimize = app.buttons["Minimize player"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 {
            if minimize.isHittable {
                break
            }
            player.swipeDown()
        }
        XCTAssertTrue(minimize.isHittable)
        minimize.tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 5))
    }
}
