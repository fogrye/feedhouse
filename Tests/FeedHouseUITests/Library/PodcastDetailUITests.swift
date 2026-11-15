import XCTest

final class PodcastDetailUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testPodcastWithoutArtworkShowsSharedFallback() {
        launch(scenario: "missingArtwork")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["No Cover Stories, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        let artwork = app.descendants(matching: .any)["podcast.detail.artwork"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 5))
        XCTAssertEqual(artwork.label, "Artwork unavailable")
        XCTAssertEqual(artwork.value as? String, "Unavailable")

        XCTAssertTrue(app.staticTexts["Uncovered"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["Artwork for Uncovered"].exists)
    }

    @MainActor
    func testPopulatedPodcastShowsDetailsAndEpisodesInOrder() {
        launch(scenario: "populated")
        openLibraryPodcast()

        XCTAssertTrue(app.staticTexts["FeedHouse"].waitForExistence(timeout: 5))
        let summary = app.staticTexts["3 episodes"]
        XCTAssertTrue(summary.exists)
        // Header layout: PodcastDetailSnapshotTests.testHeaderPlacesFollowingBesideEpisodeSummary.
        XCTAssertTrue(app.buttons["podcast.detail.following"].exists)
        XCTAssertFalse(app.staticTexts["podcast.detail.description"].exists)
        XCTAssertFalse(app.buttons["podcast.detail.about"].exists)
        XCTAssertFalse(app.staticTexts["podcast.detail.copyright"].exists)
        let categories = app.staticTexts["podcast.detail.categories"]
        XCTAssertTrue(categories.waitForExistence(timeout: 5))
        XCTAssertEqual(categories.label, "Technology · Arts › Design")
        attachScreenshot(named: "Podcast detail identity and episodes")
        XCTAssertTrue(app.staticTexts["Latest episodes"].exists)
        XCTAssertFalse(app.staticTexts["New episodes"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["podcast.detail.seeAllEpisodes"].exists)

        let episodeTitles = ["First Coordinates", "Second Bearings", "Third Horizon"]
        XCTAssertTrue(app.buttons["Third Horizon"].waitForExistence(timeout: 5))
        XCTAssertEqual(
            app.buttons
                .matching(NSPredicate(format: "label IN %@", episodeTitles))
                .allElementsBoundByIndex
                .map(\.label),
            episodeTitles
        )

        let play = app.buttons["Play First Coordinates"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, "First Coordinates, Atlas Signals")
    }

    @MainActor
    func testAboutOpensFullDescriptionAndBackRestoresPodcastDetail() {
        app.launchArguments.append("--feedhouse-detail-long-description")
        launch(scenario: "populated")
        openLibraryPodcast()

        XCTAssertFalse(app.buttons["podcast.detail.about"].exists)
        XCTAssertFalse(app.staticTexts["podcast.detail.description"].exists)
        app.buttons["podcast.more"].tap()
        let about = app.buttons["podcast.detail.about"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        XCTAssertTrue(app.staticTexts["About This Podcast"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Atlas Signals"].exists)
        XCTAssertEqual(app.staticTexts["podcast.about.categories"].label, "Technology · Arts › Design")
        XCTAssertTrue(app.links["podcast.about.website"].isHittable)
        XCTAssertEqual(app.staticTexts["podcast.about.publisher"].label, "FeedHouse")
        XCTAssertTrue(app.staticTexts["Copyright"].exists)
        XCTAssertEqual(app.staticTexts["podcast.detail.copyright"].label, "Copyright © 2026 FeedHouse")

        let description = app.staticTexts["podcast.detail.description"]
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(
                    format: "identifier == %@ AND label ENDSWITH %@",
                    "podcast.detail.description",
                    "beyond a short preview."
                )
            ).firstMatch.waitForExistence(timeout: 5)
        )
        XCTAssertGreaterThan(description.frame.height, 60)
        XCTAssertFalse(app.staticTexts["Latest episodes"].exists)
        attachScreenshot(named: "Full podcast description on About page")

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertFalse(about.exists)
        XCTAssertFalse(description.exists)
        XCTAssertTrue(app.staticTexts["Latest episodes"].exists)
    }

    @MainActor
    func testEscapedRSSWhitespaceRendersAsSpaceOnAboutPage() {
        app.launchArguments.append("--feedhouse-detail-escaped-description")
        launch(scenario: "populated")
        openLibraryPodcast()
        XCTAssertFalse(app.staticTexts["podcast.detail.description"].exists)
        app.buttons["podcast.more"].tap()
        app.buttons["podcast.detail.about"].tap()

        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(
                    format: "identifier == %@ AND label == %@",
                    "podcast.detail.description",
                    "Stories about our lives and yours."
                )
            ).firstMatch.waitForExistence(timeout: 5)
        )
    }

    @MainActor
    func testPodcastMoreQueuesLatestNext() {
        launch(scenario: "alreadyFollowing")
        openPodcastMoreAction("podcast.playNext").tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).waitForExistence(timeout: 5))
    }

    @MainActor
    func testPodcastMorePlaysLatest() {
        launch(scenario: "alreadyFollowing")
        openPodcastMoreAction("podcast.playLatest").tap()
        XCTAssertTrue(app.buttons["player.mini"].wait(for: \.label, toEqual: "Third Horizon, Atlas Signals", timeout: 5))
    }

    @MainActor
    func testCatchUpQueuesOneRowFromTheOldestEpisode() {
        // Dated episodes: First Coordinates is the newest, Third Horizon the oldest.
        app.launchArguments.append("--feedhouse-library-date-order")
        launch(scenario: "alreadyFollowing")
        openLibraryPodcast()
        app.buttons["podcast.more"].tap()
        let catchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        XCTAssertEqual(catchUp.label, "Catch Up")
        attachScreenshot(named: "Podcast catch-up menu")
        catchUp.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let row = queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-003")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Position 1 of 1")
        for newer in [":atlas-001", ":atlas-002"] {
            XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", newer)).firstMatch.exists)
        }
        attachScreenshot(named: "Up Next with the catch-up row")
    }

    @MainActor
    func testCatchUpFromHereStartsAtThatEpisode() {
        app.launchArguments.append("--feedhouse-library-date-order")
        launch(scenario: "alreadyFollowing")
        openLibraryPodcast()
        let episode = app.buttons["Second Bearings"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.press(forDuration: 1)
        let fromHere = app.buttons["episode.catchUpFromHere"]
        XCTAssertTrue(fromHere.waitForExistence(timeout: 5))
        attachScreenshot(named: "Episode context menu with Catch Up from Here")
        fromHere.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let row = queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-002")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Position 1 of 1")
        // Second Bearings is where it starts: the older Third Horizon isn't part of the catch-up.
        for other in [":atlas-001", ":atlas-003"] {
            XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", other)).firstMatch.exists)
        }
    }

    @MainActor
    func testCatchUpStopsAtNewestListenedEpisode() {
        app.launchArguments += ["--feedhouse-many-episodes", "--feedhouse-home-recent-listening"]
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "")
        podcast.tap()
        app.buttons["podcast.more"].tap()
        let catchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        XCTAssertFalse(catchUp.isEnabled)
    }

    @MainActor
    func testLibraryPodcastContextMenuMatchesDetailAndQueuesCatchUp() {
        app.launchArguments += [
            "--feedhouse-many-episodes", "--feedhouse-catch-up-queue", "--feedhouse-catch-up-older-listened"
        ]
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        podcast.press(forDuration: 1)

        let catchUp = app.buttons["library.podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        attachScreenshot(named: "Library podcast catch-up context menu")
        catchUp.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let row = queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-002")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(row.value as? String, "Position 1 of 1")
        for other in [":atlas-001", ":atlas-004", ":atlas-005"] {
            XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", other)).firstMatch.exists)
        }

        tab("Library").tap()
        podcast.tap()
        app.buttons["podcast.more"].tap()
        let detailCatchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(detailCatchUp.waitForExistence(timeout: 5))
        // The run isn't listened to yet, so the detail still offers it; starting it again keeps the one row.
        XCTAssertTrue(detailCatchUp.isEnabled)
    }

    @MainActor
    func testPodcastWithManyEpisodesShowsArchiveControls() {
        app.launchArguments.append("--feedhouse-many-episodes")
        launch(scenario: "populated")
        openLibraryPodcast()

        let newestFirst = [
            "First Coordinates",
            "Second Bearings",
            "Third Horizon",
            "Fourth Meridian",
            "Fifth Beacon",
            "Sixth Signal"
        ]
        XCTAssertTrue(app.staticTexts["Latest episodes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["First Coordinates"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Sixth Signal"].exists)

        let fifth = app.buttons["Fifth Beacon"]
        let seeAll = app.descendants(matching: .any)["podcast.detail.seeAllEpisodes"]
        let detail = app.collectionViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        for _ in 0 ..< 5 where !fifth.isHittable || !seeAll.isHittable {
            detail.swipeUp()
        }
        XCTAssertTrue(fifth.isHittable)
        XCTAssertTrue(seeAll.isHittable)
        XCTAssertEqual(seeAll.label, "See all 6 episodes")
        seeAll.tap()
        let unfilteredEpisode = app.buttons["First Coordinates"]
        XCTAssertTrue(unfilteredEpisode.waitForExistence(timeout: 5))
        unfilteredEpisode.tap()
        assertEpisodeReturnsToArchive(expectedTitle: "First Coordinates")

        assertArchiveControls(newestFirst)
    }

    @MainActor
    private func openPodcastMoreAction(_ identifier: String) -> XCUIElement {
        openLibraryPodcast()
        let more = app.buttons["podcast.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let action = app.buttons[identifier]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        return action
    }

    @MainActor
    private func assertArchiveControls(_ newestFirst: [String]) {
        XCTAssertTrue(app.navigationBars["Episodes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Atlas Signals · 6 episodes"].exists)
        let search = app.textFields["Search episodes"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))

        let sort = app.descendants(matching: .any)["podcast.episodes.sort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 5))
        XCTAssertEqual(sort.label, "Newest first")
        let hidePlayed = app.switches["podcast.episodes.hidePlayed"]
        XCTAssertTrue(hidePlayed.waitForExistence(timeout: 5))

        sort.tap()
        let oldest = app.buttons["Oldest first"]
        XCTAssertTrue(oldest.waitForExistence(timeout: 5))
        oldest.tap()
        XCTAssertEqual(
            app.buttons
                .matching(NSPredicate(format: "label IN %@", newestFirst))
                .allElementsBoundByIndex
                .map(\.label),
            Array(newestFirst.reversed())
        )

        let refreshedHidePlayed = app.switches["podcast.episodes.hidePlayed"]
        XCTAssertTrue(refreshedHidePlayed.waitForExistence(timeout: 5))
        refreshedHidePlayed.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertEqual(refreshedHidePlayed.value as? String, "1")
        XCTAssertTrue(app.buttons["Third Horizon"].waitForNonExistence(timeout: 5))

        search.tap()
        search.typeText("Fifth Beacon")
        XCTAssertEqual(
            app.buttons
                .matching(NSPredicate(format: "label IN %@", newestFirst))
                .allElementsBoundByIndex
                .map(\.label),
            ["Fifth Beacon"]
        )
        app.buttons["Fifth Beacon"].tap()
        assertEpisodeReturnsToArchive(expectedTitle: "Fifth Beacon")
        assertArchiveReturnsToPodcastDetail()
    }

    @MainActor
    private func assertEpisodeReturnsToArchive(expectedTitle: String) {
        let episodeTitle = app.staticTexts["episode.detail.title"]
        XCTAssertTrue(episodeTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(episodeTitle.label, expectedTitle)

        let episode = app.navigationBars.firstMatch
        let backButton = episode.buttons["BackButton"].exists
            ? episode.buttons["BackButton"]
            : episode.buttons.firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertTrue(app.navigationBars["Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(episodeTitle.exists)
    }

    @MainActor
    private func assertArchiveReturnsToPodcastDetail() {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, keyboard.buttons["Done"].exists {
            keyboard.buttons["Done"].tap()
        }

        let episodes = app.navigationBars["Episodes"]
        let backButton = episodes.buttons["BackButton"].exists
            ? episodes.buttons["BackButton"]
            : episodes.buttons.firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertTrue(app.staticTexts["Latest episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(episodes.exists)
    }

    @MainActor
    func testCollapsedTitleTracksDetailHeaderVisibility() {
        // The detail lists five recent episodes; at default text size it is too short to scroll the
        // title under the toolbar, which is correct. Larger text makes the header genuinely scroll away.
        app.launchArguments += [
            "--feedhouse-dock-scroll-fixture",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"
        ]
        launch(scenario: "populated")
        openLibraryPodcast()

        let detailTitle = app.staticTexts["podcast.detail.title"]
        let collapsedTitle = app.staticTexts["podcast.detail.collapsedTitle"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))
        XCTAssertFalse(collapsedTitle.exists)

        let detail = app.collectionViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        for _ in 0 ..< 5 where !collapsedTitle.exists {
            detail.swipeUp()
        }
        XCTAssertTrue(collapsedTitle.waitForExistence(timeout: 5))

        for _ in 0 ..< 5 where collapsedTitle.exists {
            detail.swipeDown()
        }
        XCTAssertTrue(collapsedTitle.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testUnfollowReturnsToTheLibrary() {
        launch(scenario: "populated")
        openLibraryPodcast()

        let following = app.buttons["podcast.detail.following"]
        XCTAssertTrue(following.waitForExistence(timeout: 5))
        following.tap()

        XCTAssertTrue(app.descendants(matching: .any)["podcast.notifications.toggle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["podcast.autoDownload.toggle"].exists)
        let unfollow = app.buttons["podcast.unfollow"]
        XCTAssertTrue(unfollow.waitForExistence(timeout: 5))
        XCTAssertTrue(unfollow.isHittable)
        XCTAssertEqual(unfollow.label, "Unfollow")
        unfollow.tap()

        XCTAssertTrue(app.buttons["library.addPodcast"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["podcast.unfollow"].exists)
    }
}
