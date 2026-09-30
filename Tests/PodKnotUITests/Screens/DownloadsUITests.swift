import XCTest

final class DownloadsUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testDownloadsRetryAndStorageRecovery() {
        launch(scenario: "downloadFailure")
        openDownloads()

        retryDownload()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))

        launch(scenario: "storageFull")
        openDownloads()
        XCTAssertTrue(downloadStatus("Storage full").waitForExistence(timeout: 5))
        retryDownload()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))
    }

    @MainActor
    func testOfflineStatesDistinguishLocalPlaybackAvailability() {
        launch(scenario: "offlineDownloaded")
        openDownloads()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))

        launch(scenario: "offlineUnavailable")
        openDownloads()
        XCTAssertTrue(downloadStatus("Download failed · Atlas Signals").waitForExistence(timeout: 5))
    }

    @MainActor
    func testSelectRemoveUndoAndSwipeRemove() {
        launch(scenario: "offlineDownloaded")
        openDownloads()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))

        app.buttons["downloads.options"].tap()
        let select = app.buttons["downloads.select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        XCTAssertFalse(app.buttons["player.mini"].isHittable)
        let list = app.descendants(matching: .any)["downloads.list"]
        let row = list.staticTexts["First Coordinates"].firstMatch
        row.tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].waitForExistence(timeout: 5))
        app.buttons["downloads.select.removeBar"].tap()
        let confirm = app.buttons["downloads.confirmRemove"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.staticTexts["Removed 1 download"].waitForExistence(timeout: 5))
        XCTAssertFalse(availableOfflineStatus.exists)
        app.buttons["downloads.undo"].tap()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))

        row.swipeLeft()
        let remove = app.buttons["Remove Download"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(app.staticTexts["Removed 1 download"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No Downloads"].waitForExistence(timeout: 5))
        // Once the toast runs out the removal is committed.
        let toast = app.staticTexts["Removed 1 download"]
        XCTAssertTrue(toast.waitForNonExistence(timeout: 10))
    }

    @MainActor
    private func openDownloads() {
        tab("Settings").tap()
        let downloads = app.buttons["settings.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 5))
        // The expanded player dock can cover this row. Scroll it into the unobstructed area
        // before tapping; XCTest otherwise hits the dock's Home tab instead.
        let dockTop = app.descendants(matching: .any)["playback.dock.expanded"].frame.minY
        for _ in 0 ..< 4 where downloads.frame.maxY >= dockTop {
            app.swipeUp()
        }
        XCTAssertLessThan(downloads.frame.maxY, dockTop)
        downloads.tap()
        XCTAssertTrue(app.descendants(matching: .any)["downloads.list"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func retryDownload() {
        let options = app.buttons["Download options for First Coordinates"]
        let downloads = app.descendants(matching: .any)["downloads.list"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 5))
        for _ in 0 ..< 5 where !options.exists || !options.isHittable {
            downloads.swipeUp()
        }
        XCTAssertTrue(options.exists)
        XCTAssertTrue(options.isHittable)
        options.tap()

        let retry = app.buttons["downloads.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.isHittable)
        retry.tap()
    }
}
