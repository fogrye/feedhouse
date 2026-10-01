import XCTest

final class HistoryUITests: PodKnotUITestCase {
    @MainActor
    func testHistoryListsListenedEpisodesNewestFirstAndFilters() {
        app.launchArguments += ["--podknot-many-episodes", "--podknot-home-recent-listening"]
        launch(scenario: "populated")
        tab("Library").tap()

        let history = app.buttons["library.history"]
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()

        // atlas-005 stays in the player, so it leads. atlas-003 was only marked played, never listened to.
        let current = row(":atlas-005")
        let newest = row(":atlas-004")
        let oldest = row(":atlas-001")
        XCTAssertTrue(current.waitForExistence(timeout: 5))
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(oldest.waitForExistence(timeout: 5))
        XCTAssertLessThan(current.frame.minY, newest.frame.minY)
        XCTAssertLessThan(newest.frame.minY, oldest.frame.minY)
        XCTAssertFalse(row(":atlas-003").exists)
        attachScreenshot("History")

        app.buttons["Finished"].tap()
        XCTAssertTrue(app.staticTexts["Nothing Finished Yet"].waitForExistence(timeout: 5))
        app.buttons["In Progress"].tap()
        XCTAssertTrue(row(":atlas-004").waitForExistence(timeout: 5))

        // Every time search opens, its field sits above the keyboard, not in the navigation bar.
        for query in ["zzz", "yyy"] {
            app.buttons["history.search"].tap()
            let field = app.textFields["history.searchField"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertLessThanOrEqual(field.frame.maxY, app.keyboards.firstMatch.frame.minY)
            XCTAssertGreaterThan(field.frame.minY, app.frame.midY / 2)
            // The title bar steps aside, leaving the filter tabs at the top.
            XCTAssertFalse(app.navigationBars["History"].isHittable)
            XCTAssertLessThan(app.buttons["All"].frame.minY, 120)
            app.typeText(query)
            XCTAssertTrue(app.staticTexts["No Results for “\(query)”"].waitForExistence(timeout: 5))
            attachScreenshot("History Search \(query)")
            app.buttons["history.closeSearch"].tap()
            XCTAssertTrue(row(":atlas-004").waitForExistence(timeout: 5))
        }
    }

    @MainActor
    func testRowOpensEpisodePlayButtonPlaysAndLongPressShowsMenu() {
        app.launchArguments += ["--podknot-many-episodes", "--podknot-home-recent-listening"]
        launch(scenario: "populated")
        tab("Library").tap()
        app.buttons["library.history"].tap()

        // The play button plays in place; it doesn't open the episode.
        let play = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "history.play.", ":atlas-004")
        ).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertFalse(app.buttons["episode.play"].waitForExistence(timeout: 2))

        let episode = row(":atlas-004")
        episode.press(forDuration: 1)
        let addToQueue = app.buttons["Add to Queue"]
        XCTAssertTrue(addToQueue.waitForExistence(timeout: 5))
        attachScreenshot("History Menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(addToQueue.waitForNonExistence(timeout: 5))

        episode.tap()
        XCTAssertTrue(app.buttons["episode.play"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testEmptyHistoryLeadsBackToLibrary() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.history"].tap()

        let browse = app.buttons["history.browseLibrary"]
        XCTAssertTrue(browse.waitForExistence(timeout: 5))
        attachScreenshot("History Empty")
        browse.tap()
        XCTAssertTrue(app.buttons["library.history"].waitForExistence(timeout: 5))
        attachScreenshot("Library")
    }

    @MainActor
    private func row(_ suffix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
                                         "history.episode.", suffix)).firstMatch
    }

    @MainActor
    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
