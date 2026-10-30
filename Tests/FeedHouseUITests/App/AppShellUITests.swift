import XCTest

final class AppShellUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testFreshEmptyLibraryKeepsAllTabsUsable() {
        launch(scenario: "emptyLibrary")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        tab("Library").tap()

        let addPodcast = app.buttons["library.addPodcast"]
        XCTAssertTrue(addPodcast.waitForExistence(timeout: 5))
        // Tab centring in the player-less dock: PlaybackDockSnapshotTests.testEmptyLibraryDockCentersTabs.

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
    func testDelayedLibrarySaveKeepsNavigationResponsiveAndPublishesPlayedRow() {
        app.launchArguments.append("--feedhouse-delay-library-save")
        launch(scenario: "populated")

        openLibraryEpisode(named: "First Coordinates")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        // Reselecting Library pops back to its root, where search lives.
        tab("Library").tap()
        let search = app.searchFields["Search Library"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Atlas")
        let podcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        let replay = app.buttons["Play from beginning First Coordinates"]
        XCTAssertTrue(replay.waitForExistence(timeout: 10))
        attachScreenshot(named: "Delayed-save committed played row")
    }

    @MainActor
    func testLibraryOrdersPodcastsByNewestPublishedEpisode() {
        app.launchArguments.append("--feedhouse-library-date-order")
        launch(scenario: "populated")
        tab("Library").tap()

        let newest = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        let older = app.descendants(matching: .any)["Local Only Dispatches, FeedHouse"]
        let undated = app.descendants(matching: .any)["No Cover Stories, FeedHouse"]
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        XCTAssertTrue(undated.waitForExistence(timeout: 5))
        XCTAssertLessThan(newest.frame.minY, older.frame.minY)
        XCTAssertLessThan(older.frame.minY, undated.frame.minY)
    }

    @MainActor
    func testLibraryBadgeCountsOnlyEpisodesNewerThanPlayback() {
        app.launchArguments.append("--feedhouse-home-releases")
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        attachScreenshot(named: "Library recent unplayed badge")

        launch(scenario: "playerPaused")
        tab("Library").tap()
        let datedPodcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(datedPodcast.waitForExistence(timeout: 5))
        XCTAssertTrue((datedPodcast.value as? String ?? "").isEmpty)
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
        openLibraryPodcast()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))

        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
        tab("Home").tap()
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))

        tab("Library").tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))

        tab("Library").tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["podcast.detail.title"].exists)

        tab("Settings").tap()
        app.buttons["settings.sync.local"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.storage.icloud"].waitForExistence(timeout: 5))
        tab("Settings").tap()
        XCTAssertTrue(app.buttons["settings.sync.local"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["settings.storage.icloud"].exists)
    }

    @MainActor
    func testPlaybackDockExpandsOnlyAtScrollTop() {
        app.launchArguments.append("--feedhouse-dock-scroll-fixture")
        launch(scenario: "populated")

        let expandedDock = app.descendants(matching: .any)["playback.dock.expanded"]
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        XCTAssertTrue(expandedDock.buttons["player.mini"].waitForExistence(timeout: 5))
        let expandedPlayerY = expandedDock.buttons["player.mini"].frame.midY
        for label in ["Home", "Library", "Up Next", "Settings"] {
            XCTAssertTrue(
                expandedDock.buttons
                    .matching(NSPredicate(format: "label == %@", label))
                    .firstMatch
                    .waitForExistence(timeout: 5)
            )
        }

        // Compact dock geometry (56 pt, mini player inside): PlaybackDockSnapshotTests.testCompactDockFitsMiniPlayer.
        let (detail, compactDock) = scrollPodcastDetailUntilDockCompacts()
        XCTAssertTrue(expandedDock.waitForNonExistence(timeout: 5))
        let compactPlayer = compactDock.buttons["player.mini"]
        XCTAssertTrue(compactPlayer.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(compactPlayer.frame.midY, expandedPlayerY + 20)

        let start = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let end = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(compactDock.exists, "Reversing scroll direction below the top must keep the dock compact")

        for _ in 0 ..< 4 where !expandedDock.exists {
            detail.swipeDown()
        }
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        XCTAssertTrue(compactDock.waitForNonExistence(timeout: 5))
    }
    @MainActor
    func testCompactSelectedTabExpandsBeforeReturningToRoot() {
        app.launchArguments.append("--feedhouse-dock-scroll-fixture")
        launch(scenario: "populated")
        let (_, compactDock) = scrollPodcastDetailUntilDockCompacts()
        let detailTitle = app.staticTexts["podcast.detail.title"]
        compactDock.buttons["playback.dock.selectedTab"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["playback.dock.expanded"].waitForExistence(timeout: 5))
        XCTAssertTrue(detailTitle.exists)

        tab("Library").tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        XCTAssertFalse(detailTitle.exists)
    }

    @MainActor
    func testCompactDockMiniPlayerControlsRemainTappable() {
        app.launchArguments.append("--feedhouse-dock-scroll-fixture")
        launch(scenario: "populated")

        let (_, compactDock) = scrollPodcastDetailUntilDockCompacts()
        let playPause = compactDock.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Play")
        playPause.tap()
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label == %@", "Pause"), object: playPause
            )], timeout: 5),
            .completed
        )

        let miniPlayer = compactDock.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.isHittable)
        miniPlayer.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.nowPlaying"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCompactDockKeepsLastSettingsRowClear() {
        launch(scenario: "populated")

        tab("Settings").tap()
        let settings = app.descendants(matching: .any)["settings.root"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        let aboutValue = app.staticTexts
            .matching(NSPredicate(format: "label == %@", "FeedHouse, Podcast player"))
            .firstMatch
        // Scroll to the end: the row can be hittable while still under the dock, before the list bottoms out.
        for _ in 0 ..< 6
        where !aboutValue.exists || !aboutValue.isHittable
            || (compactDock.exists && aboutValue.frame.maxY + 8 > compactDock.frame.minY) {
            settings.swipeUp()
        }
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

    /// Opens the fixture podcast (a List) and scrolls it until the dock collapses.
    @MainActor
    private func scrollPodcastDetailUntilDockCompacts() -> (detail: XCUIElement, compactDock: XCUIElement) {
        openLibraryPodcast()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        let detail = app.collectionViews.firstMatch
        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        for _ in 0 ..< 3 where !compactDock.exists {
            detail.swipeUp()
        }
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        return (detail, compactDock)
    }
}
