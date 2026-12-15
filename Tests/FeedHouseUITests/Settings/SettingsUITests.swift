import XCTest

final class SettingsUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testExportSubscriptionsOpensFileShareSheet() {
        launch(scenario: "populated")
        openSettings()

        let export = app.buttons["settings.subscriptions.export"]
        // The row sits below the first screen of Settings; the list only builds it once it scrolls near.
        for _ in 0 ..< 4 where !export.exists {
            app.descendants(matching: .any)["settings.root"].swipeUp()
        }
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        // The row may still sit under the floating dock; scroll it clear so the tap reaches it.
        scrollClearOfDock(export)
        export.tap()
        // The share sheet's Save to Files action is a cell or button depending on the iOS version.
        // The share sheet runs in its own process and appears slowly on a loaded machine.
        XCTAssertTrue(app.descendants(matching: .any)["Save to Files"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testSettingsPickersChoosePlaybackRateHeadphoneControlsAndDurationFormat() {
        launch(scenario: "populated")
        openSettings()

        XCTAssertFalse(app.buttons["settings.theme.link"].exists)
        for omitted in ["Theme", "Statistics", "Groups", "Watch", "Account"] {
            XCTAssertFalse(app.staticTexts[omitted].exists, omitted)
        }

        let rate = app.descendants(matching: .any)["settings.rate"]
        XCTAssertTrue(rate.waitForExistence(timeout: 5))
        rate.tap()
        let oneAndHalf = app.buttons["1.5×"]
        XCTAssertTrue(oneAndHalf.waitForExistence(timeout: 5))
        oneAndHalf.tap()

        let headphones = app.descendants(matching: .any)["settings.headphoneControls"]
        XCTAssertTrue(headphones.waitForExistence(timeout: 5))
        XCTAssertTrue(headphones.label.contains("Skip 15s / 30s"))
        headphones.tap()
        let nextEpisode = app.buttons["Next Episode"]
        XCTAssertTrue(nextEpisode.waitForExistence(timeout: 5))
        nextEpisode.tap()
        let explained = app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", "next plays the next episode in Up Next")
        ).firstMatch
        XCTAssertTrue(explained.waitForExistence(timeout: 5))
        XCTAssertTrue(headphones.label.contains("Next Episode"))

        let format = app.descendants(matching: .any)["settings.durationFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 5))
        XCTAssertTrue(format.label.contains("Hours (1:40:00)"))
        format.tap()
        let minutes = app.buttons["Minutes (100:00)"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        minutes.tap()
        let chosen = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "Minutes (100:00)"), object: format
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chosen], timeout: 5), .completed)
        // The stored choices are read back after a relaunch: SettingsPreferencesTests.
        XCTAssertTrue(rate.label.contains("1.5×"))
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
        app.launchArguments.append("--feedhouse-gpodder-connected")
        launch(scenario: "populated")
        openSettings()
        let gPodder = app.buttons["settings.sync.gpodder"]
        scrollClearOfDock(gPodder)
        XCTAssertTrue(app.staticTexts["podcasts.example.net"].exists)

        gPodder.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["sync.connecting"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["sync.syncing"].exists)
        XCTAssertTrue(app.staticTexts["podcasts.example.net"].exists)
        XCTAssertTrue(app.staticTexts["Account"].exists)
        XCTAssertTrue(app.buttons["sync.now"].exists)
        XCTAssertTrue(app.buttons["sync.repair"].exists)
        XCTAssertTrue(app.buttons["sync.disconnect"].exists)
        XCTAssertTrue(app.staticTexts["Subscriptions"].exists)
        XCTAssertTrue(app.staticTexts["Listening"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["sync.playback.work"].exists)
    }

    /// An API key connects without a model list (the server can't be reached), so the model is typed; disconnecting
    /// returns to the choices.
    @MainActor
    func testCloudModelConnectsWithAnAPIKeyAndDisconnects() {
        launch(scenario: "populated")
        openSettings()

        // Settings is a list: rows below the screen don't exist until scrolled to.
        let row = app.buttons["settings.cloudModel"]
        for _ in 0 ..< 4 where !(row.exists && row.isHittable) {
            app.descendants(matching: .any)["settings.root"].swipeUp()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Off"))
        row.tap()

        XCTAssertTrue(app.buttons["cloudModel.signInChatGPT"].waitForExistence(timeout: 5))
        let connect = app.buttons["cloudModel.connect"]
        XCTAssertFalse(connect.isEnabled)
        let server = app.textFields["cloudModel.serverURL"]
        server.tap()
        server.typeText("https://llm.example.invalid/v1")
        let key = app.secureTextFields["cloudModel.apiKey"]
        key.tap()
        key.typeText("sk-test")
        XCTAssertTrue(connect.isEnabled)
        connect.tap()

        let model = app.textFields["cloudModel.modelName"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "llm.example.invalid")).firstMatch.exists)
        model.tap()
        model.typeText("test-model")
        XCTAssertTrue(app.switches["cloudModel.alwaysUse"].exists)

        app.buttons["cloudModel.disconnect"].tap()
        XCTAssertTrue(app.buttons["cloudModel.signInChatGPT"].waitForExistence(timeout: 5))
    }

    /// Settings is a lazy list under a floating dock: rows start below the screen or under the dock. Scrolls in
    /// quarter-screen drags (a swipe flings past short sections) until the element exists, is hittable and clears the dock.
    @MainActor
    private func scrollClearOfDock(_ target: XCUIElement) {
        let dock = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "playback.dock.")
        ).firstMatch
        let root = app.descendants(matching: .any)["settings.root"]
        for _ in 0 ..< 12 {
            let clear = target.exists && target.isHittable && !(dock.exists && target.frame.maxY > dock.frame.minY)
            if clear { return }
            let start = root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            // The hold at the end stops any momentum, so each step moves a fixed distance.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
        }
    }

    @MainActor
    private func openSettings() {
        tab("Settings").tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))
    }
}
