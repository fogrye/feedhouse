import UIKit
import XCTest

final class AccessibilityUITests: PodKnotUITestCase {
    @MainActor
    func testAddPodcastRemainsUsableAtAccessibilityTextSize() {
        launchAtAccessibilityTextSize(scenario: "directorySearch")

        let addPodcast = app.buttons["library.addPodcast"]
        XCTAssertTrue(addPodcast.waitForExistence(timeout: 5))
        XCTAssertTrue(addPodcast.isHittable)
        addPodcast.tap()

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        search.tap()
        search.typeText("Atlas\n")

        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.isHittable)
        result.tap()

        let preview = app.descendants(matching: .any)["podcast.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))

        let follow = app.buttons["podcast.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        XCTAssertEqual(follow.label, "Follow Atlas Signals")
        XCTAssertTrue(follow.isEnabled)
        for _ in 0 ..< 5 {
            preview.swipeUp()
            if follow.isHittable {
                break
            }
        }
        XCTAssertTrue(follow.isHittable)

        let chooseAnother = app.buttons["Choose Another Podcast"]
        XCTAssertTrue(chooseAnother.waitForExistence(timeout: 5))
        XCTAssertTrue(chooseAnother.isEnabled)
        for _ in 0 ..< 5 {
            preview.swipeUp()
            if chooseAnother.isHittable {
                break
            }
        }
        XCTAssertTrue(chooseAnother.isHittable)
    }

    @MainActor
    func testRSSMethodSwitchRemainsHittableAtAccessibilityTextSize() {
        launchAtAccessibilityTextSize(scenario: "rssFailure")

        let addPodcast = app.buttons["library.addPodcast"]
        XCTAssertTrue(addPodcast.waitForExistence(timeout: 5))
        addPodcast.tap()

        let switchToRSS = app.buttons["Add by RSS Link"]
        for _ in 0 ..< 5 {
            app.scrollViews.firstMatch.swipeUp()
            if switchToRSS.isHittable {
                break
            }
        }
        XCTAssertTrue(switchToRSS.waitForExistence(timeout: 5))
        XCTAssertTrue(switchToRSS.isHittable)
        switchToRSS.tap()

        let preview = app.buttons["rss.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(preview.isEnabled)

        let switchToName = app.buttons["Search by Name"]
        for _ in 0 ..< 5 {
            app.scrollViews.firstMatch.swipeUp()
            if switchToName.isHittable {
                break
            }
        }
        XCTAssertTrue(switchToName.waitForExistence(timeout: 5))
        XCTAssertTrue(switchToName.isHittable)
        switchToName.tap()
        XCTAssertTrue(app.searchFields["Podcast name"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlayerProgressAdjustsAndConfirmsItsValue() {
        launch(scenario: "playerPaused")

        let miniPlayer = app.descendants(matching: .any)["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertTrue(progress.isEnabled)

        let restoredValue = "12:48 of 32:59"
        XCTAssertEqual(progress.value as? String, restoredValue)
        progress.adjust(toNormalizedSliderPosition: 0.5)

        guard let adjustedValue = progress.value as? String else {
            return XCTFail("Playback progress should expose its adjusted value.")
        }
        XCTAssertNotEqual(adjustedValue, restoredValue)
        XCTAssertTrue(adjustedValue.hasSuffix(" of 32:59"))
    }

    @MainActor
    private func launchAtAccessibilityTextSize(scenario: String) {
        app.terminate()
        app.launchEnvironment = [
            "PODKNOT_UI_TESTING": "1",
            "PODKNOT_SCENARIO": scenario,
            "PODKNOT_RESET_STATE": "1",
        ]
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName",
            UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
        ]
        app.launch()
    }
}
