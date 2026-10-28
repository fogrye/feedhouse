import XCTest

/// Up Next as the listener touches it: swipes, the Home release and episode menus, reorder handles and the inline
/// clear alert. Queue order, de-duplication and persistence across relaunch are QueueJourneyTests and
/// PlaybackRestartScenarioTests; these check only that each surface reaches them.
final class QueueJourneyUITests: FeedHouseUITestCase, @unchecked Sendable {
    private let second = "atlas-002"
    private let third = "atlas-003"

    @MainActor
    func testUpNextSwipesAndHomeReleaseMenuEditTheQueue() {
        launchHomeJourney()
        step("Swipe seeded B out of Up Next") {
            assertQueue([second, third], on: .upNext)
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
        }
        step("Home release opens B detail, whose menu adds B after C") {
            openHomeRelease()
            performDetailAction("episode.addToUpNext", queued: false)
            assertQueue([third, second], on: .upNext)
            attachScreenshot(named: "Queued C then B")
        }
        step("Queued B leaves Home releases") {
            XCTAssertTrue(homeRelease().waitForNonExistence(timeout: 5))
        }
        // This fixture finished C, so its leading swipe first offers Unplayed, then Played.
        step("Swipe C unplayed, then played, from Up Next") {
            assertQueue([third, second], on: .upNext)
            toggleBySwipe(third, to: "queue.markUnplayed")
            assertQueue([third, second], on: .upNext)
            toggleBySwipe(third, to: "queue.markPlayed")
            assertQueue([second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
    }

    @MainActor
    func testReorderCancelClearAndConfirmClearAcrossQueueSurfaces() {
        launchOrdinaryJourney()
        step("Move C above B from Up Next") {
            assertQueue([second, third], on: .upNext)
            let more = app.buttons["queue.more"]
            let reorder = app.buttons["queue.reorder"]
            XCTAssertTrue(more.waitForExistence(timeout: 5))
            more.tap()
            XCTAssertTrue(reorder.waitForExistence(timeout: 5))
            reorder.tap()
            // A tap that lands while Up Next is still settling is dropped; edit mode shows Done.
            if !app.buttons["queue.edit.done"].waitForExistence(timeout: 2) {
                more.tap()
                if reorder.waitForExistence(timeout: 5) { reorder.tap() }
            }
            XCTAssertTrue(app.buttons["queue.edit.done"].waitForExistence(timeout: 5))
            // List labels its reorder handles "Reorder" plus the row's accessibility label.
            let source = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reorder Third Horizon")).firstMatch
            let destination = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", "Reorder Second Bearings")
            ).firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            XCTAssertTrue(source.isHittable)
            let aboveFirst = destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.5))
            let handle = source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            handle.press(forDuration: 0.6, thenDragTo: aboveFirst)
            let done = app.buttons["queue.edit.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Inline queue cancel leaves reordered episodes") {
            assertQueue([third, second], on: .expandedPlayer)
            requestInlineClear()
            let dialog = app.alerts["Clear Up Next?"]
            XCTAssertTrue(dialog.waitForExistence(timeout: 5))
            dialog.buttons["Cancel"].tap()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
            assertQueue([third, second], on: .expandedPlayer)
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Drag B back above C in the player's queue") {
            assertQueue([third, second], on: .expandedPlayer)
            let source = queueRow(second)
            let destination = queueRow(third)
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            // The player's list reorders without edit mode: a long press lifts the row, then it drags.
            let handle = source.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            let aboveFirst = destination.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.1))
            handle.press(forDuration: 0.8, thenDragTo: aboveFirst, withVelocity: .slow, thenHoldForDuration: 0.5)
            assertQueue([second, third], on: .expandedPlayer)
        }
        step("Inline queue confirmed clear preserves current") {
            assertQueue([second, third], on: .expandedPlayer)
            requestInlineClear()
            let confirm = app.buttons["queue.clear.confirm"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertTrue(confirm.isHittable)
            confirm.tap()
            assertQueue([], on: .expandedPlayer)
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertQueue([], on: .upNext)
        }
    }

    @MainActor
    private func launchHomeJourney() {
        app.launchArguments = [
            "--feedhouse-gpodder-connected", "--feedhouse-library-date-order", "--feedhouse-home-releases"
        ]
        launch(scenario: "populated")
    }

    @MainActor
    private func launchOrdinaryJourney() {
        app.launchArguments = ["--feedhouse-gpodder-connected"]
        launch(scenario: "populated")
    }

    @MainActor
    private func homeRelease() -> XCUIElement {
        let home = tab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.tap()
        // Reselecting Home pops a detail page an earlier step pushed.
        if !app.navigationBars["Home"].waitForExistence(timeout: 2) {
            home.tap()
        }
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        return app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "home.new.", ":atlas-002")
        ).firstMatch
    }

    @MainActor
    private func openHomeRelease() {
        let release = homeRelease()
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        XCTAssertTrue(release.isHittable)
        release.tap()
        assertSecondDetail()
    }

    @MainActor
    private func assertSecondDetail() {
        let title = app.staticTexts["episode.detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Second Bearings")
    }

    @MainActor
    private func assertDetailMenu(queued: Bool) {
        assertSecondDetail()
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertTrue(more.isHittable)
        more.tap()
        let expected = app.buttons[queued ? "episode.removeFromUpNext" : "episode.addToUpNext"]
        XCTAssertTrue(expected.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[queued ? "episode.addToUpNext" : "episode.removeFromUpNext"].exists)
    }

    @MainActor
    private func performDetailAction(_ identifier: String, queued: Bool) {
        assertDetailMenu(queued: queued)
        let action = app.buttons[identifier]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "Missing expected detail action \(identifier)")
        XCTAssertTrue(action.isHittable)
        action.tap()
    }

    @MainActor
    private func queueRow(_ guid: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "queue.row.", ":\(guid)"
        )).firstMatch
    }

    @MainActor
    private func toggleBySwipe(_ guid: String, to identifier: String) {
        let row = queueRow(guid)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable)
        row.swipeRight()
        let toggle = app.buttons[identifier]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(toggle.isHittable)
        toggle.tap()
    }

    @MainActor
    private func removeBySwipe(_ guid: String) {
        let row = queueRow(guid)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable)
        row.swipeLeft()
        let remove = app.buttons["queue.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func requestInlineClear() {
        let clear = app.buttons["player.queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        XCTAssertTrue(app.buttons["queue.clear.confirm"].waitForExistence(timeout: 5))
    }
}
