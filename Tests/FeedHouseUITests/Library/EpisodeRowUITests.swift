import XCTest

final class EpisodeRowUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testStateCatalogRendersEveryDesignedState() {
        app.launchArguments.append("--feedhouse-episode-row-catalog")
        launch(scenario: "emptyLibrary")

        let states = [
            (identifier: "available", action: "Play", status: "Yesterday"),
            (identifier: "inProgress", action: "Play", status: "min left"),
            (identifier: "inProgress.downloaded", action: "Play", status: "min left"),
            (identifier: "playing", action: "Pause", status: "min left"),
            (identifier: "downloading", action: "Play", status: "Downloading 46%"),
            (identifier: "downloaded", action: "Play", status: "Today"),
            (identifier: "played", action: "Play", status: "Played"),
            (identifier: "failed", action: "Play", status: "Download failed"),
            (identifier: "storageBlocked", action: "Play", status: "Waiting for space"),
            (identifier: "queued", action: "Play", status: "Up Next")
        ]
        for state in states {
            let row = app.descendants(matching: .any)["episode.row.catalog.\(state.identifier)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing \(state.identifier) catalog row")
            let value = row.value as? String ?? ""
            XCTAssertTrue(
                value.contains(state.identifier),
                "Missing state key \(state.identifier) in \(value)"
            )
            XCTAssertTrue(
                value.contains(state.action),
                "Missing \(state.action) in \(state.identifier) value"
            )
            XCTAssertTrue(
                value.contains(state.status),
                "Missing \(state.status) in \(state.identifier) value"
            )
        }

        let longTitle = "What the climate data tells us about our changing cities and the " +
            "temperature record"
        let longTitleRow = app.descendants(matching: .any)["episode.row.catalog.available.long-title"]
        XCTAssertTrue(longTitleRow.waitForExistence(timeout: 5), "Missing long-title catalog row")
        XCTAssertEqual(longTitleRow.label, longTitle)
        XCTAssertEqual(longTitleRow.frame.height, 88, accuracy: 1)

        XCTAssertTrue(
            app.descendants(matching: .any)["episode.row.catalog.available.no-artwork"]
                .waitForExistence(timeout: 5),
            "Missing no-artwork catalog row"
        )
    }

    /// The fixture engine never finishes loading a newly started episode, so each row started here stays loading.
    /// Like the mini player, the row offers Pause, and tapping it pauses instead of starting the load again. Home
    /// isn't driven: Continue Listening leaves the current episode out, and its rows share the podcast rows' state.
    @MainActor
    func testRowsOfferPauseWhileTheirEpisodeLoads() {
        app.launchArguments += ["--feedhouse-many-episodes", "--feedhouse-home-recent-listening"]
        launch(scenario: "populated")
        let miniPlayPause = app.buttons["player.mini.playPause"]

        func playThenPause(_ title: String, idleAction: String) {
            let play = app.buttons["\(idleAction) \(title)"].firstMatch
            XCTAssertTrue(play.waitForExistence(timeout: 5), "No \(idleAction) for \(title)")
            play.tap()
            XCTAssertTrue(miniPlayPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
            let pause = app.buttons["Pause \(title)"].firstMatch
            XCTAssertTrue(pause.waitForExistence(timeout: 5), "\(title)'s row doesn't offer Pause while it loads")
            pause.tap()
            XCTAssertTrue(miniPlayPause.wait(for: \.label, toEqual: "Play", timeout: 5), "\(title) loaded again")
            XCTAssertTrue(app.buttons["\(idleAction) \(title)"].firstMatch.waitForExistence(timeout: 5))
        }

        tab("Library").tap()
        app.buttons["library.history"].tap()
        playThenPause("Second Bearings", idleAction: "Play")
        attachScreenshot(named: "History row paused during a load")

        openLibraryPodcast()
        playThenPause("First Coordinates", idleAction: "Play")
    }

    @MainActor
    func testNinetyFivePercentCurrentEpisodeOffersPlayAgain() {
        launch(scenario: "playerPaused")
        openPlayer()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        progress.adjust(toNormalizedSliderPosition: 0.95)
        XCTAssertTrue((progress.value as? String)?.contains("31:") == true)

        minimizePlayer()
        openLibraryPodcast()
        XCTAssertTrue(app.buttons["Play from beginning First Coordinates"].waitForExistence(timeout: 5))
    }
}
