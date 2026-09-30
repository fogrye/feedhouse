import XCTest

final class HomeUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testContinueListeningAndNewReleasesReflectSnapshot() {
        app.launchArguments.append("--podknot-home-releases")
        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "5"])
        tab("Home").tap()

        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@", "New Releases ·")
            ).firstMatch.waitForExistence(timeout: 5)
        )
        // The only listened episode is the one in the player, which the mini player already offers.
        XCTAssertFalse(app.staticTexts["Continue Listening"].exists)
        XCTAssertFalse(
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
        // atlas-005 was listened to last and stays in the player, so it is left out of the list.
        let newest = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-004")
        ).firstMatch
        let middle = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-002")
        ).firstMatch
        let oldest = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(newest.waitForExistence(timeout: 5))
        XCTAssertTrue(middle.waitForExistence(timeout: 5))
        XCTAssertTrue(oldest.waitForExistence(timeout: 5))
        XCTAssertLessThan(newest.frame.minY, middle.frame.minY)
        XCTAssertLessThan(middle.frame.minY, oldest.frame.minY)
        XCTAssertEqual(rows.count, 3)
        XCTAssertFalse(rows.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-005")).firstMatch.exists)
        XCTAssertFalse(rows.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-003")).firstMatch.exists)
    }

    @MainActor
    func testContinueListeningRowOpensEpisodeDetail() {
        app.launchArguments += ["--podknot-many-episodes", "--podknot-home-recent-listening"]
        launch(scenario: "populated")
        tab("Home").tap()

        let episode = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        let title = episode.label
        episode.tap()
        XCTAssertTrue(app.buttons["episode.play"].waitForExistence(timeout: 5))
        XCTAssertTrue(title.hasPrefix(app.staticTexts["episode.detail.title"].label))
    }

    @MainActor
    func testNeverListenedPodcastsHaveNoNewReleaseCards() {
        app.launchArguments.append("--podknot-library-date-order")
        launch(scenario: "populated")
        tab("Home").tap()

        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "New Releases ·")
        ).firstMatch.exists)
        XCTAssertFalse(app.scrollViews["home.releases"].exists)
        tab("Library").tap()
        for name in ["Atlas Signals, PodKnot", "Local Only Dispatches, PodKnot", "No Cover Stories, PodKnot"] {
            let podcast = app.descendants(matching: .any)[name]
            XCTAssertTrue(podcast.waitForExistence(timeout: 5))
            XCTAssertEqual(podcast.value as? String ?? "", "")
        }
    }

    @MainActor
    func testSingleNewEpisodeCardOpensDetailWithoutChangingCurrentUntilPlay() {
        app.launchArguments += ["--podknot-library-date-order", "--podknot-home-releases"]
        launch(scenario: "populated")
        tab("Up Next").tap()
        app.buttons["queue.more"].tap()
        app.buttons["queue.clear"].tap()
        app.buttons["queue.clear.confirm"].firstMatch.tap()
        tab("Home").tap()

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        let currentLabel = miniPlayer.label

        let newEpisode = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 1 episode")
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
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "1 new")
        tab("Home").tap()
        let remainingRelease = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "home.new.")
        ).firstMatch
        XCTAssertTrue(remainingRelease.waitForExistence(timeout: 5))
        XCTAssertTrue(remainingRelease.identifier.hasSuffix(":atlas-001"))
        attachScreenshot(named: "Current episode excluded from new releases")
    }

    @MainActor
    func testMultipleNewEpisodeCardOpensPodcastAtLatestEpisodes() {
        app.launchArguments.append("--podknot-home-releases")
        launch(scenario: "alreadyFollowing")
        tab("Home").tap()

        let card = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 2 episodes")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()

        let section = app.staticTexts["podcast.detail.latestEpisodes"]
        XCTAssertTrue(section.waitForExistence(timeout: 5))
        // The detail lists five recent episodes, so it can't always scroll the section to the very top;
        // opening "at latest episodes" means the section and its rows are on screen without scrolling.
        XCTAssertTrue(section.isHittable)
        for title in ["First Coordinates", "Second Bearings", "Third Horizon"] {
            XCTAssertTrue(app.buttons[title].isHittable, title)
        }
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Podcast detail scrolled to latest episodes"
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor
    func testHomeEpisodeCountCapsAfterNinetyNineLikeLibraryBadge() {
        app.launchArguments.append("--podknot-home-releases")
        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "103"])
        tab("Home").tap()
        let card = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 99 episodes")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))

        launch(scenario: "populated", environment: ["PODKNOT_BADGE_EPISODES": "104"])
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
        app.launchArguments.append("--podknot-home-releases")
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
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label == %@", title))
            .firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 1 episode")
        ).firstMatch.waitForExistence(timeout: 5))
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "1 new")
        attachScreenshot(named: "Library badge excludes queued release")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(
            queue.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", title.components(separatedBy: ", ").last ?? title))
                .firstMatch.waitForExistence(timeout: 5)
        )

        tab("Home").tap()
        let remaining = releases.firstMatch
        XCTAssertTrue(remaining.waitForExistence(timeout: 5))
        remaining.press(forDuration: 1)
        app.buttons["Add to Queue"].tap()
        XCTAssertTrue(app.scrollViews["home.releases"].waitForNonExistence(timeout: 5))
        attachScreenshot(named: "Home hides releases already in queue")
        tab("Library").tap()
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String ?? "", "")

        tab("Up Next").tap()
        app.buttons["queue.more"].tap()
        app.buttons["queue.clear"].tap()
        app.buttons["queue.clear.confirm"].firstMatch.tap()
        tab("Home").tap()
        XCTAssertTrue(app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Atlas Signals, 2 episodes")
        ).firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(named: "Home restores releases removed from queue")
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
