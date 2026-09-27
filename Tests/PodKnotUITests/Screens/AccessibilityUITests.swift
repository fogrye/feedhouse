import XCTest

final class AccessibilityUITests: PodKnotUITestCase, @unchecked Sendable {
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

}
