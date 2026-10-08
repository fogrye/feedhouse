import XCTest

/// Launch, scrolling and memory on the listener's real library (REVIEW.md, G4). Opt-in and phone-only:
/// `scripts/device.py seed-library`, then `scripts/device.py test --release RealLibraryPerformanceUITests`.
/// Not a `FeedHouseUITestCase`: no fixtures, and no animation speed-up, which would hide hitches.
final class RealLibraryPerformanceUITests: XCTestCase {
    // Pinned, so this can never drive the listener's own app (xyz.kuvshynov.FeedHouse).
    @MainActor private var app: XCUIApplication { XCUIApplication(bundleIdentifier: "xyz.kuvshynov.FeedHouse.qa") }

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["FEEDHOUSE_REAL_LIBRARY"] == "1",
            "Run through scripts/device.py test --release, which sets FEEDHOUSE_REAL_LIBRARY"
        )
        continueAfterFailure = false
    }

    @MainActor
    func testColdLaunch() {
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options()) {
            app.launch()
        }
    }

    @MainActor
    func testScrollingLibrary() {
        app.launch()
        openTab("dock.tab.library")
        measureScrolling(app.collectionViews.firstMatch)
    }

    @MainActor
    func testScrollingAPodcastsEpisodes() {
        app.launch()
        openTab("dock.tab.library")
        // The first podcast row: Library's rows carry no identifier, the shortcut chips do.
        let row = app.collectionViews.firstMatch.buttons
            .matching(NSPredicate(format: "identifier == '' AND label != ''")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let seeAll = app.buttons["podcast.detail.seeAllEpisodes"]
        for _ in 0 ..< 4 where !seeAll.isHittable {
            app.swipeUp()
        }
        seeAll.tap()
        measureScrolling(app.collectionViews.firstMatch)
    }

    @MainActor
    func testScrollingHistory() {
        app.launch()
        openTab("dock.tab.library")
        let history = app.buttons["library.history"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()
        measureScrolling(app.descendants(matching: .any)["history.list"])
    }

    @MainActor
    func testMemoryAcrossLibraryAndHistory() {
        measure(metrics: [XCTMemoryMetric(application: app)], options: options()) {
            app.launch()
            openTab("dock.tab.library")
            app.collectionViews.firstMatch.swipeUp(velocity: .fast)
            let history = app.buttons["library.history"]
            if history.waitForExistence(timeout: 5) {
                history.tap()
                app.descendants(matching: .any)["history.list"].swipeUp(velocity: .fast)
            }
        }
    }

    @MainActor
    private func openTab(_ identifier: String) {
        let tab = app.buttons[identifier]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
    }

    @MainActor
    private func measureScrolling(_ list: XCUIElement) {
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let options = options()
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            list.swipeUp(velocity: .fast)
            stopMeasuring()
            list.swipeDown(velocity: .fast)
        }
    }

    private func options() -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }
}
