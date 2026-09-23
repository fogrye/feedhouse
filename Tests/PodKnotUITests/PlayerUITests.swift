import XCTest

final class PlayerUITests: PodKnotUITestCase {
    @MainActor
    func testBottomAccessoryRoundTripsWithLongEpisodeTitle() {
        launch(scenario: "playerPaused")

        let shortMiniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(shortMiniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(shortMiniPlayer.isHittable)
        let shortMiniWidth = shortMiniPlayer.frame.width

        app.launchArguments.append("--podknot-player-long-title")
        launch(scenario: "playerPaused")

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.isHittable)
        let initialMiniFrame = miniPlayer.frame
        XCTAssertEqual(initialMiniFrame.width, shortMiniWidth, accuracy: 1)
        XCTAssertTrue(
            initialMiniFrame.origin.x.isFinite &&
                initialMiniFrame.origin.y.isFinite &&
                initialMiniFrame.width.isFinite &&
                initialMiniFrame.height.isFinite
        )
        XCTAssertTrue(app.frame.contains(initialMiniFrame))

        let player = openPlayer()
        let fullPlayerFrame = player.frame
        XCTAssertTrue(
            fullPlayerFrame.origin.x.isFinite &&
                fullPlayerFrame.origin.y.isFinite &&
                fullPlayerFrame.width.isFinite &&
                fullPlayerFrame.height.isFinite
        )
        XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(fullPlayerFrame))
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "intentionally long fixture title")
            ).firstMatch.waitForExistence(timeout: 5)
        )
        dismiss(player)

        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.isHittable)
        let collapsedMiniFrame = miniPlayer.frame
        XCTAssertEqual(collapsedMiniFrame.width, initialMiniFrame.width, accuracy: 1)
        XCTAssertTrue(app.frame.contains(collapsedMiniFrame))
    }

    @MainActor
    func testMiniPlayerPlayPauseTransitions() {
        launch(scenario: "playerPaused")

        let playPause = app.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Play")
        playPause.tap()
        XCTAssertEqual(playPause.label, "Pause")
    }

    @MainActor
    func testExpandedPlayerPlayPauseTransitions() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let playPause = app.buttons["player.playPause"]
        reveal(playPause, in: player)
        XCTAssertEqual(playPause.label, "Play")

        playPause.tap()
        XCTAssertEqual(playPause.label, "Pause")
        let playingAppearance = XCTAttachment(screenshot: app.screenshot())
        playingAppearance.name = "Expanded player pause control"
        playingAppearance.lifetime = .keepAlways
        add(playingAppearance)

        playPause.tap()
        XCTAssertEqual(playPause.label, "Play")
    }

    @MainActor
    func testRestoredPausedPositionDoesNotAutoplay() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let description = app.buttons["player.description"]
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        XCTAssertTrue(description.label.contains("A first dispatch from the edge of the map."))
        XCTAssertFalse(description.label.contains("<"))

        let playPause = app.buttons["player.playPause"]
        reveal(playPause, in: player)
        XCTAssertEqual(playPause.label, "Play")

        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        XCTAssertEqual(progress.value as? String, "12:48 of 32:59")
        description.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlayerTitlesOpenEpisodeAndPodcast() {
        launch(scenario: "playerPaused")
        _ = openPlayer()

        let episodeTitle = app.buttons["player.episodeTitle"]
        XCTAssertTrue(episodeTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(episodeTitle.label, "First Coordinates")
        episodeTitle.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Show less"].exists)

        launch(scenario: "playerPaused")
        _ = openPlayer()

        let podcastTitle = app.buttons["player.podcastTitle"]
        XCTAssertTrue(podcastTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(podcastTitle.label, "Atlas Signals")
        podcastTitle.tap()
        XCTAssertTrue(app.navigationBars["Atlas Signals"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlayerMoreActionsMarkStateAndNavigate() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let more = app.buttons["player.more"]
        reveal(more, in: player)
        more.tap()

        let markPlayed = app.buttons["player.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.episodeInfo"].exists)
        XCTAssertTrue(app.buttons["player.viewPodcast"].exists)
        XCTAssertFalse(app.buttons["Clear Up Next"].exists)
        markPlayed.tap()

        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markUnplayed = app.buttons["player.markUnplayed"]
        XCTAssertTrue(markUnplayed.waitForExistence(timeout: 5))
        markUnplayed.tap()

        more.tap()
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))

        launch(scenario: "playerPaused")
        let infoPlayer = openPlayer()
        let infoMore = app.buttons["player.more"]
        reveal(infoMore, in: infoPlayer)
        infoMore.tap()
        app.buttons["player.episodeInfo"].tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))

        launch(scenario: "playerPaused")
        let podcastPlayer = openPlayer()
        let podcastMore = app.buttons["player.more"]
        reveal(podcastMore, in: podcastPlayer)
        podcastMore.tap()
        app.buttons["player.viewPodcast"].tap()
        let podcastTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(podcastTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(podcastTitle.label, "Atlas Signals")
    }

    @MainActor
    func testChapterSeekbarDisplaysActiveChapterAndSeeks() {
        launch(scenario: "playerChapters")

        let player = openPlayer()
        let chapterHeading = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Chapter 3 · Forest signals")
        ).firstMatch
        XCTAssertTrue(chapterHeading.waitForExistence(timeout: 5))
        let chapterCount = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Chapter 3 of 6")
        ).firstMatch
        XCTAssertTrue(chapterCount.waitForExistence(timeout: 5))

        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        guard let restoredValue = progress.value as? String else {
            return XCTFail("Playback progress should expose its restored value.")
        }
        progress.adjust(toNormalizedSliderPosition: 0.5)
        guard let adjustedValue = progress.value as? String else {
            return XCTFail("Playback progress should expose its adjusted value.")
        }
        XCTAssertNotEqual(adjustedValue, restoredValue)
    }

    @MainActor
    func testBufferingAndFailureRemainActionable() {
        launch(scenario: "buffering")

        let bufferingPlayer = openPlayer()
        XCTAssertTrue(app.staticTexts["Buffering"].waitForExistence(timeout: 5))
        let bufferingPlay = app.buttons["player.playPause"]
        reveal(bufferingPlay, in: bufferingPlayer)
        XCTAssertEqual(bufferingPlay.label, "Play")
        bufferingPlay.tap()
        XCTAssertTrue(app.staticTexts["Playing"].waitForExistence(timeout: 5))
        dismiss(bufferingPlayer)

        launch(scenario: "playbackFailure")

        let failedPlayer = openPlayer()
        let retry = app.buttons["player.playPause"]
        reveal(retry, in: failedPlayer)
        XCTAssertEqual(retry.label, "Retry playback")
        retry.tap()
        XCTAssertTrue(app.staticTexts["Loading"].waitForExistence(timeout: 5))
        XCTAssertEqual(retry.label, "Pause")
    }

    @MainActor
    func testUnknownDurationDisablesSeeking() {
        launch(scenario: "unknownDuration")

        let player = openPlayer()
        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        XCTAssertFalse(progress.isEnabled)
        XCTAssertEqual(progress.value as? String, "Duration unavailable")
    }

    @MainActor
    func testMissingArtworkUsesFallbackInPreparedSnapshot() {
        launch(scenario: "missingArtwork")

        let player = openPlayer()
        let artwork = player.descendants(matching: .any)["artwork.placeholder"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 5))
        XCTAssertEqual(artwork.value as? String, "Unavailable")
    }

    @MainActor
    private func openPlayer() -> XCUIElement {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.isHittable)
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        return player
    }

    @MainActor
    private func reveal(_ control: XCUIElement, in player: XCUIElement) {
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 {
            if control.isHittable {
                return
            }
            player.swipeUp()
        }
        XCTAssertTrue(control.isHittable)
    }

    @MainActor
    private func dismiss(_ player: XCUIElement) {
        let minimize = app.buttons["Minimize player"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 {
            if minimize.isHittable {
                break
            }
            player.swipeDown()
        }
        XCTAssertTrue(minimize.isHittable)
        minimize.tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 5))
    }
}
