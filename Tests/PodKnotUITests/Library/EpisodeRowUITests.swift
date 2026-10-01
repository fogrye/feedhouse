import XCTest

final class EpisodeRowUITests: PodKnotUITestCase, @unchecked Sendable {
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
            (identifier: "queued", action: "Next")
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

        XCTAssertTrue(
            app.descendants(matching: .any)["episode.row.catalog.available.no-artwork"]
                .waitForExistence(timeout: 5),
            "Missing no-artwork catalog row"
        )
    }

    @MainActor
    func testNinetyFivePercentCurrentEpisodeUsesReplayAction() {
        launch(scenario: "playerPaused")
        openPlayer()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        progress.adjust(toNormalizedSliderPosition: 0.95)
        XCTAssertTrue((progress.value as? String)?.contains("31:") == true)

        minimizePlayer()
        openLibraryPodcast()
        XCTAssertTrue(app.buttons["Replay First Coordinates"].waitForExistence(timeout: 5))
    }
}
