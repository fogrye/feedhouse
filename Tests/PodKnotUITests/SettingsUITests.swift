import XCTest

final class SettingsUITests: PodKnotUITestCase {
    @MainActor
    func testSettingsShowsAndPersistsThemeSelection() {
        launch(scenario: "populated")
        openSettings()

        XCTAssertTrue(app.buttons["settings.theme.link"].exists)
        app.buttons["settings.theme.link"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].waitForExistence(timeout: 5))

        let petrol = app.buttons["settings.theme.petrol"]
        let ember = app.buttons["settings.theme.ember"]
        let leaf = app.buttons["settings.theme.leaf"]
        XCTAssertTrue(petrol.exists)
        XCTAssertTrue(ember.exists)
        XCTAssertTrue(leaf.exists)
        XCTAssertTrue(app.staticTexts["Petrol"].exists)
        XCTAssertTrue(app.staticTexts["Ember"].exists)
        XCTAssertTrue(app.staticTexts["Leaf"].exists)
        XCTAssertTrue(app.staticTexts["Calm and premium"].exists)
        XCTAssertTrue(app.staticTexts["Editorial and energetic"].exists)
        XCTAssertTrue(app.staticTexts["Fresh and optimistic"].exists)
        XCTAssertTrue(petrol.isSelected)

        ember.tap()
        XCTAssertTrue(ember.isSelected)
        XCTAssertFalse(petrol.isSelected)

        launch(scenario: "populated", resetState: false)
        openSettings()
        app.buttons["settings.theme.link"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.theme.ember"].isSelected)

        for omitted in ["Sync", "Statistics", "Groups", "Watch", "Account"] {
            XCTAssertFalse(app.staticTexts[omitted].exists)
        }
    }

    @MainActor
    func testSettingsPersistsPlaybackDefault() {
        launch(scenario: "populated")
        openSettings()

        let rate = app.descendants(matching: .any)["settings.rate"]
        XCTAssertTrue(rate.waitForExistence(timeout: 5))
        rate.tap()
        let oneAndHalf = app.buttons["1.5×"]
        XCTAssertTrue(oneAndHalf.waitForExistence(timeout: 5))
        oneAndHalf.tap()

        launch(scenario: "populated", resetState: false)
        openSettings()
        let restoredRate = app.descendants(matching: .any)["settings.rate"]
        XCTAssertTrue(restoredRate.waitForExistence(timeout: 5))
        XCTAssertTrue(restoredRate.label.contains("1.5×"))
    }

    @MainActor
    private func openSettings() {
        tab("Settings").tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))
    }
}
