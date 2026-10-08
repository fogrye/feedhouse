import XCTest

final class RestorationUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testRelaunchOfflineQueuePlaybackRestoresPaused() {
        launch(scenario: "offlineDownloaded")
        relaunchPreservingState()
        assertRestoredPlayback()

        assertQueue(["atlas-002", "atlas-003"], on: .upNext)

        openDownloadsFromLibrary()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))
    }

    @MainActor
    private func assertRestoredPlayback() {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, "First Coordinates, Atlas Signals")
        openPlayer()

        let play = app.buttons["player.playPause"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.label, "Play")
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "12:48 of 32:59")
        minimizePlayer()
    }
}
