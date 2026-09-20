import XCTest

final class RestorationUITests: PodKnotUITestCase {
    @MainActor
    func testRelaunchOfflineQueuePlaybackRestoresPaused() {
        launch(scenario: "offlineDownloaded")
        assertRestoredPlayback()

        launch(scenario: "offlineDownloaded", resetState: false)
        assertRestoredPlayback()

        tab("Up Next").tap()
        XCTAssertTrue(app.descendants(matching: .any)["queue.list"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Second Bearings"].exists)
        XCTAssertTrue(app.staticTexts["Third Horizon"].exists)

        tab("Settings").tap()
        let downloads = app.buttons["settings.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 5))
        downloads.tap()
        XCTAssertTrue(app.descendants(matching: .any)["downloads.list"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Available offline"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func assertRestoredPlayback() {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, "First Coordinates, Atlas Signals")
        miniPlayer.tap()

        let play = app.buttons["player.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.label, "Play")
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "12:48 of 32:59")
        app.buttons["Minimize player"].tap()
    }
}
