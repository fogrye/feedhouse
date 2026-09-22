import XCTest

final class AppShellUITests: PodKnotUITestCase {
    @MainActor
    func testFreshEmptyLibraryKeepsAllTabsUsable() {
        launch(scenario: "emptyLibrary")

        let addPodcast = app.buttons["library.addPodcast"]
        XCTAssertTrue(addPodcast.waitForExistence(timeout: 5))
        let dock = app.descendants(matching: .any)["playback.dock.expanded"]
        let homeTab = dock.buttons["Home"]
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(homeTab.waitForExistence(timeout: 5))
        XCTAssertEqual(
            homeTab.frame.minY - dock.frame.minY,
            dock.frame.maxY - homeTab.frame.maxY,
            accuracy: 1
        )

        tab("Home").tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))

        tab("Up Next").tap()
        XCTAssertTrue(app.descendants(matching: .any)["queue.empty"].waitForExistence(timeout: 5))

        tab("Settings").tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))

        tab("Library").tap()
        XCTAssertTrue(addPodcast.waitForExistence(timeout: 5))
    }

    @MainActor
    func testDraggingDockHighlightSelectsDestinationTab() {
        launch(scenario: "populated")

        let library = tab("Library")
        let settings = tab("Settings")
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.waitForExistence(timeout: 5))

        library.press(forDuration: 0.2, thenDragTo: settings)

        XCTAssertTrue(app.descendants(matching: .any)["settings.root"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlayerAndLibraryNavigationSurviveTabSwitch() {
        launch(scenario: "populated")

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        XCTAssertTrue(app.navigationBars["Atlas Signals"].waitForExistence(timeout: 5))

        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
        tab("Home").tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))

        tab("Library").tap()
        XCTAssertTrue(app.navigationBars["Atlas Signals"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlaybackDockCollapsesAndExpandsWithRootScrollDirection() {
        app.launchArguments.append("--podknot-dock-scroll-fixture")
        launch(scenario: "populated")

        let expandedDock = app.descendants(matching: .any)["playback.dock.expanded"]
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        XCTAssertTrue(expandedDock.buttons["player.mini"].waitForExistence(timeout: 5))
        for label in ["Home", "Library", "Up Next", "Settings"] {
            XCTAssertTrue(
                expandedDock.buttons
                    .matching(NSPredicate(format: "label == %@", label))
                    .firstMatch
                    .waitForExistence(timeout: 5)
            )
        }

        tab("Home").tap()
        let home = app.collectionViews.firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        home.swipeUp()

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        XCTAssertEqual(compactDock.frame.height, 56, accuracy: 1)
        XCTAssertTrue(expandedDock.waitForNonExistence(timeout: 5))

        home.swipeDown()
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        XCTAssertTrue(compactDock.waitForNonExistence(timeout: 5))
    }
    @MainActor
    func testCompactDockKeepsLastSettingsRowClear() {
        launch(scenario: "populated")

        tab("Settings").tap()
        let settings = app.descendants(matching: .any)["settings.root"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.swipeUp()

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        let aboutValue = app.staticTexts
            .matching(NSPredicate(format: "label == %@", "PodKnot, Podcast player"))
            .firstMatch
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        XCTAssertTrue(aboutValue.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(aboutValue.frame.maxY + 8, compactDock.frame.minY)
    }

    @MainActor
    func testPlaybackDockPersistsAcrossTabSwitches() {
        launch(scenario: "populated")

        let expandedDock = app.descendants(matching: .any)["playback.dock.expanded"]
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        let expandedFrame = expandedDock.frame
        let miniPlayer = expandedDock.descendants(matching: .any)["player.mini"]
        let playPause = expandedDock.descendants(matching: .any)["player.mini.playPause"]

        for destination in ["Home", "Settings"] {
            let destinationTab = expandedDock.buttons
                .matching(NSPredicate(format: "label == %@", destination))
                .firstMatch
            XCTAssertTrue(destinationTab.waitForExistence(timeout: 5))
            destinationTab.tap()
            XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 5))
            XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
            XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
            XCTAssertTrue(playPause.waitForExistence(timeout: 5))
            XCTAssertEqual(expandedDock.frame.origin.x, expandedFrame.origin.x, accuracy: 1)
            XCTAssertEqual(expandedDock.frame.origin.y, expandedFrame.origin.y, accuracy: 1)
            XCTAssertEqual(expandedDock.frame.width, expandedFrame.width, accuracy: 1)
            XCTAssertEqual(expandedDock.frame.height, expandedFrame.height, accuracy: 1)
        }
    }

}
