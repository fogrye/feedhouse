import XCTest

final class DownloadsUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testDownloadsRetryAndStorageRecovery() {
        launch(scenario: "downloadFailure")
        openDownloads()

        retryDownload()
        XCTAssertTrue(app.staticTexts["Available offline"].waitForExistence(timeout: 5))

        launch(scenario: "storageFull")
        openDownloads()
        XCTAssertTrue(app.staticTexts["Storage full"].waitForExistence(timeout: 5))
        retryDownload()
        XCTAssertTrue(app.staticTexts["Available offline"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testOfflineStatesDistinguishLocalPlaybackAvailability() {
        launch(scenario: "offlineDownloaded")
        openDownloads()
        XCTAssertTrue(app.staticTexts["Available offline"].waitForExistence(timeout: 5))

        launch(scenario: "offlineUnavailable")
        openDownloads()
        XCTAssertTrue(app.staticTexts["Offline"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.scrollViews["downloads.list"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func retryDownload() {
        let options = app.buttons["Download options for First Coordinates"]
        let downloads = app.scrollViews["downloads.list"]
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
