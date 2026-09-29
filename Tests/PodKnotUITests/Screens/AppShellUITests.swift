import XCTest

final class AppShellUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testFreshEmptyLibraryKeepsAllTabsUsable() {
        launch(scenario: "emptyLibrary")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 5))
        tab("Library").tap()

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
    func testDelayedLibrarySaveKeepsNavigationResponsiveAndPublishesPlayedRow() {
        app.launchArguments.append("--podknot-delay-library-save")
        launch(scenario: "populated")

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier CONTAINS %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()

        tab("Library").tap()
        let search = app.searchFields["Search Library"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Atlas")
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        let replay = app.buttons["Replay First Coordinates"]
        XCTAssertTrue(replay.waitForExistence(timeout: 10))
        attachScreenshot(named: "Delayed-save committed played row")
    }

    @MainActor
    func testLibraryOrdersPodcastsByNewestPublishedEpisode() {
        app.launchArguments.append("--podknot-library-date-order")
        launch(scenario: "populated")
        tab("Library").tap()

        let newest = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        let older = app.descendants(matching: .any)["Local Only Dispatches, PodKnot"]
        let undated = app.descendants(matching: .any)["No Cover Stories, PodKnot"]
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        XCTAssertTrue(undated.waitForExistence(timeout: 5))
        XCTAssertLessThan(newest.frame.minY, older.frame.minY)
        XCTAssertLessThan(older.frame.minY, undated.frame.minY)
    }

    @MainActor
    func testLibraryBadgeCountsOnlyEpisodesNewerThanPlayback() {
        app.launchArguments.append("--podknot-home-releases")
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        attachScreenshot(named: "Library recent unplayed badge")

        launch(scenario: "playerPaused")
        tab("Library").tap()
        let datedPodcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(datedPodcast.waitForExistence(timeout: 5))
        XCTAssertTrue((datedPodcast.value as? String ?? "").isEmpty)

        launch(scenario: "alreadyFollowing", environment: ["PODKNOT_BADGE_EPISODES": "100"])
        tab("Library").tap()
        let ninetyNine = app.buttons["Atlas Signals"]
        XCTAssertTrue(ninetyNine.waitForExistence(timeout: 5))
        XCTAssertEqual(ninetyNine.value as? String, "99 new")

        launch(scenario: "alreadyFollowing", environment: ["PODKNOT_BADGE_EPISODES": "101"])
        tab("Library").tap()
        let hundred = app.buttons["Atlas Signals"]
        XCTAssertTrue(hundred.waitForExistence(timeout: 5))
        XCTAssertEqual(hundred.value as? String, "99+ new")
    }

    @MainActor
    func testLongLibraryTitleFadesBesideNewBadge() {
        app.launchArguments += ["--podknot-detail-long-titles", "--podknot-home-releases"]
        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "6"])
        tab("Library").tap()

        let title = "Field Atlas: Stories of Nature, Science, and the Places We Call Home"
        let podcast = app.descendants(matching: .any)["\(title), PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        attachScreenshot(named: "Long library title beside badge")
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
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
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
        app.buttons["settings.theme.link"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.theme"].waitForExistence(timeout: 5))
        tab("Settings").tap()
        XCTAssertTrue(app.buttons["settings.theme.link"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["settings.theme"].exists)
    }

    @MainActor
    func testPlaybackDockExpandsOnlyAtScrollTop() {
        app.launchArguments.append("--podknot-dock-scroll-fixture")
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

        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
        let detail = app.scrollViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        for _ in 0 ..< 4 {
            detail.swipeUp()
        }

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        XCTAssertEqual(compactDock.frame.height, 56, accuracy: 1)
        XCTAssertTrue(expandedDock.waitForNonExistence(timeout: 5))
        let compactPlayer = compactDock.buttons["player.mini"]
        let compactPlayPause = compactDock.buttons["player.mini.playPause"]
        XCTAssertTrue(compactPlayer.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(compactPlayer.frame.midY, expandedPlayerY + 20)
        XCTAssertGreaterThanOrEqual(compactPlayer.frame.minY, compactDock.frame.minY - 1)
        XCTAssertLessThanOrEqual(compactPlayer.frame.maxY, compactDock.frame.maxY + 1)
        XCTAssertLessThanOrEqual(compactPlayPause.frame.maxX, compactDock.frame.maxX + 1)

        let start = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let end = detail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(compactDock.exists, "Reversing scroll direction below the top must keep the dock compact")

        for _ in 0 ..< 4 {
            detail.swipeDown()
        }
        XCTAssertTrue(expandedDock.waitForExistence(timeout: 5))
        XCTAssertTrue(compactDock.waitForNonExistence(timeout: 5))
    }
    @MainActor
    func testSelectedCompactTabExpandsDock() {
        app.launchArguments.append("--podknot-dock-scroll-fixture")
        launch(scenario: "populated")

        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
        let detail = app.scrollViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        detail.swipeUp()

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        compactDock.buttons["playback.dock.selectedTab"].tap()

        XCTAssertTrue(app.descendants(matching: .any)["playback.dock.expanded"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].exists)
    }

    @MainActor
    func testCompactSelectedTabExpandsBeforeReturningToRoot() {
        app.launchArguments.append("--podknot-dock-scroll-fixture")
        launch(scenario: "populated")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        let detailTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        let detail = app.scrollViews.firstMatch
        for _ in 0 ..< 5 where !compactDock.exists {
            detail.swipeUp()
        }
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        compactDock.buttons["playback.dock.selectedTab"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["playback.dock.expanded"].waitForExistence(timeout: 5))
        XCTAssertTrue(detailTitle.exists)

        tab("Library").tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        XCTAssertFalse(detailTitle.exists)
    }

    @MainActor
    func testCompactDockMiniPlayerControlsRemainTappable() {
        app.launchArguments.append("--podknot-dock-scroll-fixture")
        launch(scenario: "populated")

        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
        let detail = app.scrollViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        detail.swipeUp()

        let compactDock = app.descendants(matching: .any)["playback.dock.compact"]
        XCTAssertTrue(compactDock.waitForExistence(timeout: 5))
        let playPause = compactDock.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Play")
        playPause.tap()
        XCTAssertEqual(playPause.label, "Pause")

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
    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

}
