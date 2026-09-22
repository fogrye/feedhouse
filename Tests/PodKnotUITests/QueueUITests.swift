import XCTest

final class QueueUITests: PodKnotUITestCase {
    @MainActor
    func testPlayerQueueExpandsInlineAndClosesWithoutDismissingPlayer() {
        launch(scenario: "populated")

        let player = openPlayer()
        let playerQueue = app.buttons["player.queue"]
        reveal(playerQueue, in: player)
        playerQueue.tap()

        let queue = app.descendants(matching: .any)["player.queue.expanded"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(player.exists)
        XCTAssertFalse(app.sheets.element.exists)
        for control in [
            app.buttons["player.playPause"],
            app.buttons["player.skipBackward"],
            app.buttons["player.skipForward"],
            playerQueue,
            app.buttons["player.more"]
        ] {
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            XCTAssertTrue(control.isHittable)
        }

        playerQueue.tap()
        XCTAssertTrue(queue.waitForNonExistence(timeout: 5))
        XCTAssertTrue(player.waitForExistence(timeout: 5))

    }

    @MainActor
    func testExpandedPlayerQueueSwipesPlayedAndRemove() {
        launch(scenario: "populated")

        let player = openPlayer()
        let playerQueue = app.buttons["player.queue"]
        reveal(playerQueue, in: player)
        playerQueue.tap()

        XCTAssertTrue(app.descendants(matching: .any)["player.queue.expanded"].waitForExistence(timeout: 5))
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))

        let second = queueEpisode(named: "Second Bearings", in: queue)
        let third = queueEpisode(named: "Third Horizon", in: queue)
        reveal(second, in: queue)
        second.swipeRight()
        let played = app.buttons["queue.markPlayed"]
        XCTAssertTrue(played.waitForExistence(timeout: 5))
        played.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))

        reveal(third, in: queue)
        third.swipeLeft()
        let remove = app.buttons["queue.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(third.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testUpNextShowsOnlyUpcomingEpisodesAndSupportsEditing() {
        launch(scenario: "populated")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Second Bearings", in: queue).waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "First Coordinates", in: queue).waitForNonExistence(timeout: 5))

        let reorder = app.buttons["queue.reorder"]
        XCTAssertTrue(reorder.waitForExistence(timeout: 5))
        reorder.tap()
        XCTAssertTrue(app.buttons["queue.edit.cancel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["queue.edit.done"].waitForExistence(timeout: 5))
        app.buttons["queue.edit.cancel"].tap()
    }

    @MainActor
    func testClearQueueRequiresConfirmationAndKeepsCurrentPlaybackInDock() {
        launch(scenario: "populated")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let more = app.buttons["queue.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()

        let clear = app.buttons["queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let confirm = app.buttons["queue.clear.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].label.contains("First Coordinates"))
        XCTAssertTrue(queueEpisode(named: "First Coordinates", in: queue).waitForNonExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Second Bearings", in: queue).waitForNonExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func openPlayer() -> XCUIElement {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        return player
    }

    @MainActor
    private func queueEpisode(named title: String, in queue: XCUIElement) -> XCUIElement {
        queue.descendants(matching: .any)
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
}
