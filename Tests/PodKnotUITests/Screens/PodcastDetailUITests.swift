import XCTest

final class PodcastDetailUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testPodcastWithoutArtworkShowsSharedFallback() {
        launch(scenario: "missingArtwork")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["No Cover Stories, PodKnot"]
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
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        XCTAssertTrue(app.staticTexts["PodKnot"].waitForExistence(timeout: 5))
        let summary = app.staticTexts["3 episodes"]
        XCTAssertTrue(summary.exists)
        let following = app.buttons["podcast.detail.following"]
        XCTAssertTrue(following.exists)
        XCTAssertGreaterThan(following.frame.midX, summary.frame.midX)
        XCTAssertLessThan(abs(following.frame.midY - summary.frame.midY), 12)
        XCTAssertFalse(app.staticTexts["podcast.detail.description"].exists)
        XCTAssertFalse(app.buttons["podcast.detail.about"].exists)
        XCTAssertFalse(app.staticTexts["podcast.detail.copyright"].exists)
        let categories = app.staticTexts["podcast.detail.categories"]
        XCTAssertTrue(categories.waitForExistence(timeout: 5))
        XCTAssertEqual(categories.label, "Technology · Arts › Design")
        XCTAssertGreaterThan(categories.frame.minY, following.frame.maxY)
        let metadataAppearance = XCTAttachment(screenshot: app.screenshot())
        metadataAppearance.name = "Podcast detail identity and episodes"
        metadataAppearance.lifetime = .keepAlways
        add(metadataAppearance)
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
        app.launchArguments.append("--podknot-detail-long-description")
        launch(scenario: "populated")
        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()

        XCTAssertFalse(app.buttons["podcast.detail.about"].exists)
        XCTAssertFalse(app.staticTexts["podcast.detail.description"].exists)
        app.buttons["podcast.more"].tap()
        let about = app.buttons["podcast.detail.about"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        XCTAssertTrue(app.staticTexts["About This Podcast"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Atlas Signals"].exists)
        XCTAssertEqual(app.staticTexts["podcast.about.categories"].label, "Technology · Arts › Design")
        XCTAssertTrue(app.buttons["podcast.about.website"].isHittable)
        XCTAssertEqual(app.staticTexts["podcast.about.publisher"].label, "PodKnot")
        XCTAssertTrue(app.staticTexts["Copyright"].exists)
        XCTAssertEqual(app.staticTexts["podcast.detail.copyright"].label, "Copyright © 2026 PodKnot")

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
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Full podcast description on About page"
        capture.lifetime = .keepAlways
        add(capture)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertFalse(about.exists)
        XCTAssertFalse(description.exists)
        XCTAssertTrue(app.staticTexts["Latest episodes"].exists)
    }

    @MainActor
    func testEscapedRSSWhitespaceRendersAsSpaceOnAboutPage() {
        app.launchArguments.append("--podknot-detail-escaped-description")
        launch(scenario: "populated")
        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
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
    func testPodcastMorePlaysLatestAndQueuesItNext() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        let more = app.buttons["podcast.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let playNext = app.buttons["podcast.playNext"]
        XCTAssertTrue(playNext.waitForExistence(timeout: 5))
        playNext.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(
            queue.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", "Third Horizon"))
                .firstMatch
                .waitForExistence(timeout: 5)
        )

        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let refreshedPodcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(refreshedPodcast.waitForExistence(timeout: 5))
        refreshedPodcast.tap()
        let refreshedMore = app.buttons["podcast.more"]
        XCTAssertTrue(refreshedMore.waitForExistence(timeout: 5))
        refreshedMore.tap()
        let playLatest = app.buttons["podcast.playLatest"]
        XCTAssertTrue(playLatest.waitForExistence(timeout: 5))
        playLatest.tap()

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, "Third Horizon, Atlas Signals")
    }

    @MainActor
    func testCatchUpQueuesOldestToNewestWhenPodcastHasNoListeningHistory() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
        app.buttons["podcast.more"].tap()
        let catchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        let menuAppearance = XCTAttachment(screenshot: app.screenshot())
        menuAppearance.name = "Podcast catch-up menu"
        menuAppearance.lifetime = .keepAlways
        add(menuAppearance)
        catchUp.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        for (number, position) in [(1, 1), (2, 2), (3, 3)] {
            let row = queue.buttons.matching(
                NSPredicate(format: "identifier ENDSWITH %@", String(format: ":atlas-%03d", number))
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.value as? String, "Position \(position) of 3")
        }
    }

    @MainActor
    func testCatchUpBadgeBoundary() {
        app.launchArguments += [
            "--podknot-many-episodes", "--podknot-catch-up-queue", "--podknot-catch-up-older-listened"
        ]
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        podcast.tap()
        app.buttons["podcast.more"].tap()
        let catchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        catchUp.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        for (number, position) in [(2, 1), (1, 2)] {
            let row = queue.buttons.matching(
                NSPredicate(format: "identifier ENDSWITH %@", String(format: ":atlas-%03d", number))
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.value as? String, "Position \(position) of 2")
        }
        XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-004")).firstMatch.exists)
        XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-005")).firstMatch.exists)
    }

    @MainActor
    func testCatchUpStopsAtNewestListenedEpisode() {
        app.launchArguments += ["--podknot-many-episodes", "--podknot-home-recent-listening"]
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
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
            "--podknot-many-episodes", "--podknot-catch-up-queue", "--podknot-catch-up-older-listened"
        ]
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertEqual(podcast.value as? String, "2 new")
        podcast.press(forDuration: 1)

        let catchUp = app.buttons["library.podcast.queueCatchUp"]
        XCTAssertTrue(catchUp.waitForExistence(timeout: 5))
        let menuAppearance = XCTAttachment(screenshot: app.screenshot())
        menuAppearance.name = "Library podcast catch-up context menu"
        menuAppearance.lifetime = .keepAlways
        add(menuAppearance)
        catchUp.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        for (number, position) in [(2, 1), (1, 2)] {
            let row = queue.buttons.matching(
                NSPredicate(format: "identifier ENDSWITH %@", String(format: ":atlas-%03d", number))
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.value as? String, "Position \(position) of 2")
        }
        XCTAssertFalse(queue.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ":atlas-004")).firstMatch.exists)

        tab("Library").tap()
        podcast.tap()
        app.buttons["podcast.more"].tap()
        let detailCatchUp = app.buttons["podcast.queueCatchUp"]
        XCTAssertTrue(detailCatchUp.waitForExistence(timeout: 5))
        XCTAssertFalse(detailCatchUp.isEnabled)
    }

    @MainActor
    func testPodcastWithManyEpisodesShowsArchiveControls() {
        app.launchArguments.append("--podknot-many-episodes")
        launch(scenario: "populated")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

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
            "--podknot-dock-scroll-fixture",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"
        ]
        launch(scenario: "populated")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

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
    func testLongPodcastTitleUsesFullWidthIdentityHeader() {
        let title = "Field Atlas: Stories of Nature, Science, and the Places We Call Home"
        app.launchArguments.append("--podknot-detail-long-titles")
        launch(scenario: "populated")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["\(title), PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

        let detailTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(detailTitle.label, title)

        let titleFrame = detailTitle.frame
        XCTAssertGreaterThan(titleFrame.height, 80)
        XCTAssertGreaterThan(titleFrame.width, app.frame.width * 0.75)
        XCTAssertTrue(app.frame.contains(titleFrame))

        let episodes = app.staticTexts["Latest episodes"]
        XCTAssertTrue(episodes.waitForExistence(timeout: 5))
        XCTAssertLessThan(titleFrame.maxY, episodes.frame.minY)
    }

    @MainActor
    func testUnfollowReturnsToTheLibrary() {
        launch(scenario: "populated")
        tab("Library").tap()

        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()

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
