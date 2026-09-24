import XCTest

final class HomeUITests: PodKnotUITestCase {
    @MainActor
    func testContinueListeningAndNewReleasesReflectSnapshot() {
        launch(scenario: "populated")
        tab("Home").tap()

        XCTAssertTrue(app.staticTexts["Continue Listening"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "New Releases ·")
            ).firstMatch.waitForExistence(timeout: 5)
        )
        XCTAssertTrue(
            app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
            ).firstMatch.exists
        )
        XCTAssertTrue(
            app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "home.new.")
            ).firstMatch.exists
        )
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Home H2 rows and releases"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testContinueListeningShowsThreeMostRecentlyPlayedUnfinishedEpisodes() {
        app.launchArguments += ["--podknot-many-episodes", "--podknot-home-recent-listening"]
        launch(scenario: "populated")
        tab("Home").tap()

        let rows = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
        )
        XCTAssertEqual(rows.count, 3)
        let newest = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-005")
        ).firstMatch
        let middle = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-004")
        ).firstMatch
        let oldest = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-002")
        ).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(middle.waitForExistence(timeout: 5))
        XCTAssertTrue(oldest.waitForExistence(timeout: 5))
        XCTAssertLessThan(newest.frame.minY, middle.frame.minY)
        XCTAssertLessThan(middle.frame.minY, oldest.frame.minY)
        XCTAssertFalse(rows.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")).firstMatch.exists)
        XCTAssertFalse(rows.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-003")).firstMatch.exists)
    }

    @MainActor
    func testContinueListeningRowOpensEpisodeDetail() {
        launch(scenario: "populated")
        tab("Home").tap()

        let episode = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.buttons["episode.play"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["First Coordinates"].exists)
    }

    @MainActor
    func testReleasesScrollHorizontallyInPublicationOrder() {
        app.launchArguments.append("--podknot-library-date-order")
        launch(scenario: "populated")
        tab("Home").tap()

        XCTAssertTrue(app.staticTexts["New Releases · 3"].waitForExistence(timeout: 5))
        let carousel = app.scrollViews["home.releases"]
        XCTAssertTrue(carousel.waitForExistence(timeout: 5))
        let atlas = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals,")).firstMatch
        let local = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Local Only Dispatches,")
        ).firstMatch
        XCTAssertTrue(atlas.waitForExistence(timeout: 5))
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertLessThan(atlas.frame.minX, local.frame.minX)
        carousel.swipeLeft()
        let undated = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "No Cover Stories,")
        ).firstMatch
        XCTAssertTrue(undated.waitForExistence(timeout: 5))
        XCTAssertTrue(undated.isHittable)
    }

    @MainActor
    func testSingleNewEpisodeCardOpensDetailWithoutChangingCurrentUntilPlay() {
        app.launchArguments.append("--podknot-library-date-order")
        launch(scenario: "populated")
        tab("Home").tap()

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        let currentLabel = miniPlayer.label

        let newEpisode = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Local Only Dispatches, 1 episode")
        ).firstMatch
        XCTAssertTrue(newEpisode.waitForExistence(timeout: 5))
        XCTAssertTrue(newEpisode.isHittable)
        newEpisode.tap()

        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, currentLabel)

        play.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertNotEqual(miniPlayer.label, currentLabel)
    }

    @MainActor
    func testMultipleNewEpisodeCardOpensPodcastAtLatestEpisodes() {
        app.launchArguments.append("--podknot-many-episodes")
        launch(scenario: "alreadyFollowing")
        tab("Home").tap()

        let card = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 2 episodes")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let section = app.staticTexts["podcast.detail.latestEpisodes"]
        XCTAssertTrue(section.waitForExistence(timeout: 5))
        XCTAssertEqual(section.label, "Latest episodes")
        XCTAssertLessThan(section.frame.minY, app.frame.height / 2)
        XCTAssertTrue(app.buttons["First Coordinates"].exists)
        XCTAssertTrue(app.buttons["Second Bearings"].exists)
        XCTAssertTrue(app.buttons["Third Horizon"].exists)
        XCTAssertFalse(app.staticTexts["New episodes"].exists)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Podcast detail scrolled to latest episodes"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testHomeEpisodeCountCapsAfterNinetyNineLikeLibraryBadge() {
        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "100"])
        tab("Home").tap()
        let card = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 99 episodes")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))

        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "101"])
        tab("Home").tap()
        let cappedCard = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 99+ episodes")
        ).firstMatch
        XCTAssertTrue(cappedCard.waitForExistence(timeout: 5))
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "99+ new")
    }

    @MainActor
    func testHomeReleaseCanBeQueuedFromContextMenu() {
        launch(scenario: "alreadyFollowing")
        tab("Home").tap()

        let releases = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.new."))
        let release = releases.firstMatch
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        let title = release.label
        release.press(forDuration: 1)
        let addToQueue = app.buttons["Add to Queue"]
        XCTAssertTrue(addToQueue.waitForExistence(timeout: 5))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "New release card context preview"
        preview.lifetime = .keepAlways
        add(preview)
        addToQueue.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(
            queue.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", title.components(separatedBy: ", ").last ?? title))
                .firstMatch.waitForExistence(timeout: 5)
        )
    }
}
