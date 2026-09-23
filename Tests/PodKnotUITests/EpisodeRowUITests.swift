import XCTest

final class EpisodeRowUITests: PodKnotUITestCase {
    @MainActor
    func testStateCatalogRendersEveryDesignedState() {
        app.launchArguments.append("--podknot-episode-row-catalog")
        launch(scenario: "emptyLibrary")

        let states = [
            (identifier: "available", action: "Play"),
            (identifier: "inProgress", action: "Play"),
            (identifier: "playing", action: "Pause"),
            (identifier: "downloading", action: "Pause"),
            (identifier: "downloaded", action: "Play"),
            (identifier: "played", action: "Replay"),
            (identifier: "failed", action: "Retry"),
            (identifier: "storageBlocked", action: "Manage"),
            (identifier: "queued", action: "More")
        ]
        for state in states {
            let row = app.descendants(matching: .any)["episode.row.catalog.\(state.identifier)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing \(state.identifier) catalog row")
            let value = row.value as? String ?? ""
            XCTAssertTrue(value.contains(state.identifier))
            XCTAssertTrue(
                value.contains(state.action),
                "Missing \(state.action) in \(state.identifier) value"
            )
        }

        let longTitle = "What the climate data tells us about our changing cities and the " +
            "temperature record"
        let longTitleRow = app.descendants(matching: .any)["episode.row.catalog.available.long-title"]
        XCTAssertTrue(longTitleRow.waitForExistence(timeout: 5), "Missing long-title catalog row")
        XCTAssertEqual(longTitleRow.label, longTitle)
        XCTAssertEqual(longTitleRow.frame.height, 88, accuracy: 1)

        for identifier in ["episode.row.catalog.available.no-artwork"] {
            let row = app.descendants(matching: .any)[identifier]
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing \(identifier) catalog row")
        }
    }

    @MainActor
    func testNinetyFivePercentCurrentEpisodeUsesReplayAction() {
        launch(scenario: "playerPaused")

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        progress.adjust(toNormalizedSliderPosition: 0.95)
        XCTAssertTrue((progress.value as? String)?.contains("31:") == true)

        let minimize = app.buttons["Minimize player"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        minimize.tap()
        openPodcastRows()
        let replay = app.buttons["Replay First Coordinates"]
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        XCTAssertEqual(replay.label, "Replay First Coordinates")
    }

    @MainActor
    func testMarkPlayedShowsReplayActionInPodcastRow() {
        launch(scenario: "alreadyFollowing")
        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        let episodeInfo = app.navigationBars["Episode Info"]
        let back = episodeInfo.buttons["BackButton"].exists
            ? episodeInfo.buttons["BackButton"]
            : episodeInfo.buttons.firstMatch
        back.tap()
        openPodcastRows()
        let replay = app.buttons["Replay First Coordinates"]
        XCTAssertTrue(replay.waitForExistence(timeout: 5))
        XCTAssertEqual(replay.label, "Replay First Coordinates")
    }

    @MainActor
    private func openPodcastRows() {
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        XCTAssertTrue(app.buttons["First Coordinates"].waitForExistence(timeout: 5))
    }
}
