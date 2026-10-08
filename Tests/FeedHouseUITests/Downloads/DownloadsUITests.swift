import XCTest

final class DownloadsUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testDownloadsRetryAndStorageRecovery() {
        launch(scenario: "downloadFailure")
        openDownloadsFromLibrary()

        retryDownload()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))

        launch(scenario: "storageFull")
        openDownloadsFromLibrary()
        XCTAssertTrue(downloadStatus("Storage full").waitForExistence(timeout: 5))
        retryDownload()
        XCTAssertTrue(availableOfflineStatus.waitForExistence(timeout: 5))
    }

    @MainActor
    func testOfflineUnavailableEpisodeShowsFailedDownload() {
        // The downloaded counterpart is asserted by testSelectRemoveUndoAndSwipeRemove.
        launch(scenario: "offlineUnavailable")
        openDownloadsFromLibrary()
        XCTAssertTrue(downloadStatus("Download failed · Atlas Signals").waitForExistence(timeout: 5))
    }

    @MainActor
    func testSelectRemoveUndoAndSwipeRemove() {
        launch(scenario: "offlineDownloaded")
        openDownloadsFromLibrary()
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
    private func retryDownload() {
        let options = app.buttons["Download options for First Coordinates"]
        // Both download fixtures list a single row.
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertTrue(options.isHittable)
        options.tap()

        let retry = app.buttons["downloads.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.isHittable)
        retry.tap()
    }
}
