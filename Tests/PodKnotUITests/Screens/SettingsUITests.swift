import XCTest

final class SettingsUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testExportSubscriptionsOpensFileShareSheet() {
        launch(scenario: "populated")
        openSettings()

        let export = app.buttons["settings.subscriptions.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        XCTAssertTrue(app.staticTexts["Save to Files"].waitForExistence(timeout: 5))
    }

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

        for omitted in ["Statistics", "Groups", "Watch", "Account"] {
            XCTAssertFalse(app.staticTexts[omitted].exists)
        }
    }

    @MainActor
    func testSettingsShowsDisconnectedSyncAndValidatesSetup() {
        launch(scenario: "populated")
        openSettings()

        XCTAssertTrue(app.descendants(matching: .any)["settings.sync.local"].exists)
        XCTAssertTrue(app.staticTexts["On this iPhone"].exists)
        XCTAssertTrue(app.staticTexts["Primary"].exists)

        let gPodder = app.buttons["settings.sync.gpodder"]
        XCTAssertTrue(gPodder.exists)
        XCTAssertTrue(app.staticTexts["Not configured"].exists)
        gPodder.tap()

        let serverURL = app.textFields["sync.serverURL"]
        let username = app.textFields["sync.username"]
        let secret = app.textFields["sync.secret"]
        let test = app.buttons["sync.test"]
        let connect = app.buttons["sync.connect"]
        XCTAssertTrue(serverURL.waitForExistence(timeout: 5))
        XCTAssertTrue(username.exists)
        XCTAssertTrue(secret.exists)
        XCTAssertTrue(test.exists)
        XCTAssertTrue(connect.exists)
        XCTAssertFalse(test.isEnabled)
        XCTAssertFalse(connect.isEnabled)

        serverURL.tap()
        serverURL.typeText("https://podcasts.example.net")
        username.tap()
        username.typeText("yurii")
        secret.tap()
        secret.typeText("app-token")
        XCTAssertTrue(test.isEnabled)
        XCTAssertTrue(connect.isEnabled)
    }

    @MainActor
    func testConnectedGPodderSettingsShowsSyncActions() {
        app.launchArguments.append("--podknot-gpodder-connected")
        launch(scenario: "populated")
        openSettings()
        XCTAssertTrue(app.staticTexts["podcasts.example.net"].exists)

        app.buttons["settings.sync.gpodder"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["sync.connecting"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["sync.syncing"].exists)
        XCTAssertTrue(app.staticTexts["podcasts.example.net"].exists)
        XCTAssertTrue(app.staticTexts["Configured as yurii"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Last successful exchange of both domains:")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["sync.now"].exists)
        XCTAssertTrue(app.buttons["sync.repair"].exists)
        XCTAssertTrue(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "automatic repairs wait for external power")
        ).firstMatch.exists)
        XCTAssertTrue(app.buttons["sync.disconnect"].exists)
        XCTAssertTrue(app.staticTexts["Subscriptions"].exists)
        XCTAssertTrue(app.staticTexts["Listening"].exists)
        XCTAssertTrue(app.staticTexts["Downloads remain on this iPhone."].exists)
    }

    @MainActor
    func testConfiguredAccountIsVisibleWhenServerFailsWithoutStartupProbe() throws {
        let server = try GPodderTestServer(persistentSubscriptionFailure: 500)
        defer { server.stop() }
        app.launchArguments.append("--podknot-gpodder-connected")
        launch(
            scenario: "populated",
            environment: ["PODKNOT_GPO_SERVER_URL": server.url.absoluteString]
        )
        openSettings()
        let gPodder = app.buttons["settings.sync.gpodder"]
        XCTAssertTrue(gPodder.waitForExistence(timeout: 5))
        gPodder.tap()
        XCTAssertTrue(app.buttons["sync.repair"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].exists)
        XCTAssertFalse(app.alerts["gPodder Sync"].exists)
        XCTAssertTrue(server.orderedRequests.isEmpty, "Restoring a configured account must not probe the server")

        app.buttons["sync.repair"].tap()
        XCTAssertNotNil(server.waitForRequest(timeout: 10))
        XCTAssertTrue(app.buttons["sync.disconnect"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured.offline"].waitForExistence(timeout: 10))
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
    func testSettingsPersistsLongDurationFormat() {
        launch(scenario: "populated")
        openSettings()

        let format = app.descendants(matching: .any)["settings.durationFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 5))
        XCTAssertTrue(format.label.contains("Hours (1:40:00)"))
        format.tap()
        let minutes = app.buttons["Minutes (100:00)"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        minutes.tap()

        launch(scenario: "populated", resetState: false)
        openSettings()
        let restoredFormat = app.descendants(matching: .any)["settings.durationFormat"]
        XCTAssertTrue(restoredFormat.waitForExistence(timeout: 5))
        XCTAssertTrue(restoredFormat.label.contains("Minutes (100:00)"))
    }

    @MainActor
    private func openSettings() {
        tab("Settings").tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))
    }
}
