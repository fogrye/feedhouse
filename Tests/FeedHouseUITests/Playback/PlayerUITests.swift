import XCTest

final class PlayerUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testBottomAccessoryRoundTripsWithLongEpisodeTitle() {
        // Long-title mini player width and fit: PlaybackDockSnapshotTests.testLongEpisodeTitleKeepsMiniPlayerWidth.
        app.launchArguments.append("--feedhouse-player-long-title")
        launch(scenario: "playerPaused")

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.isHittable)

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
    }

    @MainActor
    func testExpandedPlayerTitleKeepsScrollingAfterReturningFromHome() {
        app.launchArguments.append("--feedhouse-player-long-title")
        launch(scenario: "playerPaused")
        openPlayer()
        let title = app.buttons["player.episodeTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(isScrolling(title), "The long title should scroll in the expanded player")

        // Leaving the foreground is enough; the app needn't reach suspension for the title to stop.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))

        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(isScrolling(title), "The title should resume scrolling in the player the app returned to")
    }

    @MainActor
    func testExpandedPlayerPlayPauseTransitions() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let playPause = app.buttons["player.playPause"]
        reveal(playPause, in: player)
        XCTAssertEqual(playPause.label, "Play")

        playPause.tap()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        attachScreenshot(named: "Expanded player pause control")

        playPause.tap()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Play", timeout: 5))
    }

    @MainActor
    func testPlayAtZeroRemainingStartsQueuedEpisodeWithoutClosingPlayer() {
        app.launchArguments.append("--feedhouse-near-end")
        launch(scenario: "populated")
        let player = openPlayer()
        let time = app.buttons["player.timeRemaining"]
        reveal(time, in: player)
        XCTAssertEqual(time.value as? String, "0:00")
        let play = app.buttons["player.playPause"]
        reveal(play, in: player)
        play.tap()
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.episodeTitle"].wait(for: \.label, toEqual: "Second Bearings", timeout: 5))
        XCTAssertTrue(play.wait(for: \.label, toEqual: "Pause", timeout: 5))
    }

    @MainActor
    func testForwardAtZeroRemainingStartsQueuedEpisode() {
        app.launchArguments.append("--feedhouse-near-end")
        launch(scenario: "populated")
        let player = openPlayer()
        let time = app.buttons["player.timeRemaining"]
        reveal(time, in: player)
        XCTAssertEqual(time.value as? String, "0:00")
        let forward = app.buttons["player.skipForward"]
        reveal(forward, in: player)
        forward.tap()
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.episodeTitle"].wait(for: \.label, toEqual: "Second Bearings", timeout: 5))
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
    }

    @MainActor
    func testRemainingTimeTogglesToTotalDurationAndPersistsAcrossLaunch() {
        launch(scenario: "playerPaused")
        let player = openPlayer()
        let time = app.buttons["player.timeRemaining"]
        reveal(time, in: player)
        XCTAssertEqual(time.label, "Time remaining")
        XCTAssertEqual(time.value as? String, "20:11")
        time.tap()
        XCTAssertEqual(time.label, "Total duration")
        XCTAssertEqual(time.value as? String, "32:59")
        attachScreenshot(named: "Player total duration after time-label tap")

        relaunchPreservingState()
        let reopened = openPlayer()
        let persistedTime = app.buttons["player.timeRemaining"]
        reveal(persistedTime, in: reopened)
        XCTAssertEqual(persistedTime.label, "Total duration")
        XCTAssertEqual(persistedTime.value as? String, "32:59")
        persistedTime.tap()
        XCTAssertEqual(persistedTime.label, "Time remaining")
        XCTAssertEqual(persistedTime.value as? String, "20:11")
    }
    @MainActor
    func testPlayerDescriptionBlockOpensExpandedEpisodeDescriptionFromHeadingAndEdge() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let description = app.buttons["player.description"]
        reveal(description, in: player)
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(description.frame.height, 40)
        XCTAssertTrue(description.label.contains("ABOUT THIS EPISODE"))
        XCTAssertFalse(app.buttons["player.details"].exists)
        attachScreenshot(named: "Player episode description without arrow")
        description.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1)).tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["episode.notes"].label.contains("final coordinates"))

        goBack()
        let reopenedPlayer = openPlayer()
        let reopenedDescription = app.buttons["player.description"]
        reveal(reopenedDescription, in: reopenedPlayer)
        reopenedDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.1)).tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
    }

    /// From another tab the player switches to Home and opens the episode there; doing both in one update left a
    /// blank page under the bar (from Up Next's root, and from an episode page pushed on Library).
    @MainActor
    func testPlayerDescriptionOpensTheEpisodeFromOtherTabs() {
        launch(scenario: "playerPaused")

        func openDescription(_ from: String) {
            let player = openPlayer()
            let description = app.buttons["player.description"]
            reveal(description, in: player)
            description.tap()
            XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5), "Blank from \(from)")
        }

        tab("Up Next").tap()
        openDescription("Up Next")
        openLibraryEpisode(named: "Second Bearings")
        openDescription("a Library episode page")
    }

    @MainActor
    func testPlayerChapterPickerSelectsAChapterAndSeeksPlayback() {
        launch(scenario: "playerChapters")

        openPlayer()
        let chapterPicker = app.buttons["player.chapters"]
        XCTAssertTrue(chapterPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(chapterPicker.label.contains("3 of 6"))
        chapterPicker.tap()

        let chapterList = app.descendants(matching: .any)["chapters.list"]
        XCTAssertTrue(chapterList.waitForExistence(timeout: 5))
        let activeChapter = app.staticTexts["chapters.activeCount"]
        XCTAssertTrue(activeChapter.waitForExistence(timeout: 5))
        XCTAssertEqual(activeChapter.label, "3 of 6")
        assertFooterHiddenBehindPanel(includingChapterHeading: true)
        let chapterAd = app.descendants(matching: .any)["player.chapter.1.ad"]
        XCTAssertTrue(chapterAd.waitForExistence(timeout: 5))
        XCTAssertTrue(chapterAd.label.contains("Ad"))
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        guard let initialProgress = progress.value as? String else {
            return XCTFail("Expanded chapter seek bar should expose its playback position.")
        }
        progress.adjust(toNormalizedSliderPosition: 0.95)
        XCTAssertNotEqual(progress.value as? String, initialProgress)
        let chapterCountUpdated = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "6 of 6"),
            object: activeChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chapterCountUpdated], timeout: 5), .completed)

        XCTAssertTrue(chapterList.waitForExistence(timeout: 5))
        attachScreenshot(named: "Expanded player chapter picker")
        let selectedChapter = app.descendants(matching: .any)["player.chapter.5"]
        for _ in 0 ..< 5 where !selectedChapter.isHittable {
            chapterList.swipeUp()
        }
        let chapterIsHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: selectedChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chapterIsHittable], timeout: 5), .completed)
        selectedChapter.tap()
        let closeChapters = app.buttons["chapters.close"]
        if closeChapters.exists {
            closeChapters.tap()
        }

        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, "27:20 of 32:59")
        let collapsedChapterCount = app.buttons["player.chapters"]
        XCTAssertTrue(collapsedChapterCount.waitForExistence(timeout: 5))
        XCTAssertTrue(collapsedChapterCount.label.contains("6 of 6"))
        XCTAssertTrue(app.staticTexts["ABOUT THIS EPISODE"].waitForExistence(timeout: 5))
        attachScreenshot(named: "Normal player after chapter selection")
    }

    @MainActor
    func testPlayerTitlesOpenEpisodeAndPodcast() {
        launch(scenario: "playerPaused")
        openPlayer()

        let episodeTitle = app.buttons["player.episodeTitle"]
        XCTAssertTrue(episodeTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(episodeTitle.label, "First Coordinates")
        episodeTitle.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Show less"].exists)

        goBack()
        openPlayer()

        let podcastTitle = app.buttons["player.podcastTitle"]
        XCTAssertTrue(podcastTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(podcastTitle.label, "Atlas Signals")
        podcastTitle.tap()
        let detailTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(detailTitle.label, "Atlas Signals")
    }

    @MainActor
    func testPlayerMoreActionsMarkStateAndNavigate() {
        launch(scenario: "playerPaused")

        openMoreActions()
        XCTAssertTrue(app.buttons["player.markPlayed"].exists)
        XCTAssertFalse(app.buttons["Clear Up Next"].exists)
        app.buttons["player.episodeInfo"].tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))

        goBack()
        openMoreActions()
        app.buttons["player.viewPodcast"].tap()
        let podcastTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(podcastTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(podcastTitle.label, "Atlas Signals")

        let more = openMoreActions()
        app.buttons["player.markPlayed"].tap()
        // Like an actual end with nothing queued, completing the episode closes the player.
        XCTAssertTrue(more.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSleepMenuShowsChapterAndCountdownAndCanCancel() {
        launch(scenario: "playerChapters")
        let player = openPlayer()
        let timer = app.buttons["player.sleepTimer"]
        reveal(timer, in: player)
        timer.tap()
        XCTAssertTrue(app.buttons["player.sleep.15"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.sleep.60"].exists)
        XCTAssertTrue(app.buttons["player.sleep.chapter"].exists)
        XCTAssertTrue(app.buttons["player.sleep.episode"].exists)
        attachScreenshot(named: "Sleep menu covering moon control")
        app.buttons["player.queue"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["player.sleep.15"].waitForNonExistence(timeout: 2))
        XCTAssertFalse(app.descendants(matching: .any)["player.queue.expanded"].exists)
        timer.tap()
        XCTAssertTrue(app.buttons["player.sleep.chapter"].waitForExistence(timeout: 5))
        app.buttons["player.sleep.chapter"].tap()
        XCTAssertEqual(timer.label, "Sleep at end of chapter")

        timer.tap()
        XCTAssertTrue(app.buttons["player.sleep.cancel"].waitForExistence(timeout: 5))
        app.buttons["player.sleep.15"].tap()
        XCTAssertEqual(timer.label, "Sleep timer active")
        attachScreenshot(named: "Active full moon countdown")
        timer.tap()
        XCTAssertEqual(app.buttons["player.sleep.cancel"].label, "Cancel timer")
        attachScreenshot(named: "Red cancel timer action")
        app.buttons["player.sleep.cancel"].tap()
        XCTAssertEqual(timer.label, "Sleep timer")
    }

    @MainActor
    func testSleepMenuFullCellsAndDragSelectTheReleaseTarget() {
        launch(scenario: "playerChapters")
        let player = openPlayer()
        let timer = app.buttons["player.sleepTimer"]
        reveal(timer, in: player)

        // Like a system menu, a press on the moon slides onto an option and lifts to pick it;
        // lifting on the moon itself only opens the menu.
        let moon = timer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let screen = app.coordinate(withNormalizedOffset: .zero)
        let outside = app.buttons["player.queue"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let chapter = app.buttons["player.sleep.chapter"]
        timer.tap()
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        XCTAssertFalse(chapter.waitForNonExistence(timeout: 0.5))
        let chapterCenter = screen.withOffset(CGVector(dx: chapter.frame.midX, dy: chapter.frame.midY))
        outside.tap()
        XCTAssertTrue(chapter.waitForNonExistence(timeout: 2))
        XCTAssertEqual(timer.label, "Sleep timer")
        moon.press(forDuration: 0.3, thenDragTo: chapterCenter)
        XCTAssertEqual(timer.label, "Sleep at end of chapter")
        XCTAssertTrue(chapter.waitForNonExistence(timeout: 2))

        // An active timer adds Cancel at the bottom, which moves the minute row up.
        let fifteen = app.buttons["player.sleep.15"]
        timer.tap()
        XCTAssertTrue(fifteen.waitForExistence(timeout: 5))
        XCTAssertFalse(fifteen.waitForNonExistence(timeout: 0.5))
        let fifteenCenter = screen.withOffset(CGVector(dx: fifteen.frame.midX, dy: fifteen.frame.midY))
        outside.tap()
        XCTAssertTrue(fifteen.waitForNonExistence(timeout: 2))
        moon.press(forDuration: 0.3, thenDragTo: fifteenCenter)
        XCTAssertEqual(timer.label, "Sleep timer active")
        XCTAssertTrue(fifteen.waitForNonExistence(timeout: 2))

        timer.tap()
        let thirty = app.buttons["player.sleep.30"]
        XCTAssertTrue(thirty.waitForExistence(timeout: 5))
        thirty.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertEqual(timer.label, "Sleep timer active")

        timer.tap()
        let episode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        let start = fifteen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = episode.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.4, thenDragTo: end)
        XCTAssertEqual(timer.label, "Sleep at end of episode")
        XCTAssertTrue(app.buttons["player.sleep.15"].waitForNonExistence(timeout: 2))
        timer.tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        attachScreenshot(named: "Selected episode cell and equal chapter boundaries")

        chapter.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertEqual(timer.label, "Sleep at end of chapter")
        timer.tap()
        attachScreenshot(named: "Selected chapter cell within equal bounds")

        launch(scenario: "playerPaused")
        let noChaptersPlayer = openPlayer()
        let noChaptersTimer = app.buttons["player.sleepTimer"]
        reveal(noChaptersTimer, in: noChaptersPlayer)
        noChaptersTimer.tap()
        let onlyEpisode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(onlyEpisode.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["player.sleep.chapter"].exists)
        onlyEpisode.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(noChaptersTimer.label, "Sleep at end of episode")
    }

    @MainActor
    func testSleepMenuUsesHoursForLongRemainingTime() {
        launch(scenario: "playerPaused")
        let player = openPlayer()
        let speed = app.buttons["player.speed"]
        reveal(speed, in: player)
        speed.tap()
        let halfSpeed = app.menuItems["0.5×"]
        XCTAssertTrue(halfSpeed.waitForExistence(timeout: 5))
        halfSpeed.tap()

        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        progress.adjust(toNormalizedSliderPosition: 0)
        let timer = app.buttons["player.sleepTimer"]
        reveal(timer, in: player)
        let playCenter = app.buttons["player.playPause"].frame.midX
        timer.tap()
        XCTAssertEqual(app.buttons["player.sleep.60"].label, "1h")
        let episode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(episode.label.contains("1h 6m left"), episode.label)
        attachScreenshot(named: "Sleep timer with hours display")
        episode.tap()
        XCTAssertEqual(app.buttons["player.playPause"].frame.midX, playCenter, accuracy: 1)
        XCTAssertGreaterThanOrEqual(timer.frame.minX, app.buttons["player.skipForward"].frame.maxX)
        XCTAssertLessThanOrEqual(timer.frame.maxX, player.frame.maxX)
        attachScreenshot(named: "Active sleep timer with hours display")
    }

    @MainActor
    func testEndOfEpisodeSleepUsesActualDurationAndCurrentSpeed() {
        launch(scenario: "playerPaused")
        tab("Settings").tap()
        let format = app.descendants(matching: .any)["settings.durationFormat"]
        format.tap()
        let minutes = app.buttons["Minutes (100:00)"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        minutes.tap()
        let player = openPlayer()
        let speed = app.buttons["player.speed"]
        reveal(speed, in: player)
        speed.tap()
        let halfSpeed = app.menuItems["0.5×"]
        XCTAssertTrue(halfSpeed.waitForExistence(timeout: 5))
        halfSpeed.tap()

        let timer = app.buttons["player.sleepTimer"]
        reveal(timer, in: player)
        timer.tap()
        XCTAssertEqual(app.buttons["player.sleep.60"].label, "60m")
        let episode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        XCTAssertTrue(episode.label.contains("41 min left"), episode.label)
        episode.tap()
        XCTAssertEqual(timer.label, "Sleep at end of episode")
        attachScreenshot(named: "End-of-episode sleep estimate at half speed")

        speed.tap()
        let normalSpeed = app.menuItems["1×"]
        XCTAssertTrue(normalSpeed.waitForExistence(timeout: 5))
        normalSpeed.tap()
        attachScreenshot(named: "End-of-episode sleep estimate after changing to normal speed")
        timer.tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        XCTAssertTrue(episode.label.contains("21 min left"), episode.label)
    }

    @MainActor
    func testBufferingAndFailureRemainActionable() {
        launch(scenario: "buffering")

        let bufferingPlayer = openPlayer()
        let bufferingControl = app.buttons["player.playPause"]
        reveal(bufferingControl, in: bufferingPlayer)
        XCTAssertEqual(bufferingControl.label, "Pause")
        // Waiting only pulses the seek bar; words are kept for failure.
        XCTAssertFalse(app.staticTexts["player.status"].exists)
        bufferingControl.tap()
        XCTAssertTrue(bufferingControl.wait(for: \.label, toEqual: "Play", timeout: 5))
        bufferingControl.tap()
        XCTAssertTrue(bufferingControl.wait(for: \.label, toEqual: "Pause", timeout: 5))
        dismiss(bufferingPlayer)

        launch(scenario: "playbackFailure")

        let failedPlayer = openPlayer()
        let retry = app.buttons["player.playPause"]
        reveal(retry, in: failedPlayer)
        XCTAssertEqual(retry.label, "Retry playback")
        XCTAssertEqual(app.staticTexts["player.status"].label, "Unable to play")
        retry.tap()
        XCTAssertTrue(retry.wait(for: \.label, toEqual: "Pause", timeout: 5))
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
    func testDraggingLowerOnSeekBarScrubsMoreSlowly() throws {
        launch(scenario: "playerPaused")
        let player = openPlayer()
        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)

        func scrubbedSeconds(dragging offset: CGVector) throws -> Int {
            progress.adjust(toNormalizedSliderPosition: 0)
            let origin = progress.coordinate(withNormalizedOffset: .zero)
            let thumb = origin.withOffset(CGVector(dx: 11, dy: 13))
            thumb.press(forDuration: 0.1, thenDragTo: thumb.withOffset(offset))
            return try elapsedSeconds(of: progress)
        }

        let levelDrag = try scrubbedSeconds(dragging: CGVector(dx: 150, dy: 0))
        let lowerReach = app.windows.firstMatch.frame.maxY - 40 - (progress.frame.minY + 13)
        let lowerDrag = try scrubbedSeconds(dragging: CGVector(dx: 150, dy: min(320, lowerReach)))
        XCTAssertGreaterThan(levelDrag, 0)
        XCTAssertLessThan(Double(lowerDrag), Double(levelDrag) / 2)
        XCTAssertTrue(app.buttons["player.playPause"].isHittable)
    }

    @MainActor
    func testTappingSeekBarOpensChaptersButThumbDoesNot() {
        launch(scenario: "playerChapters")
        let player = openPlayer()
        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        progress.adjust(toNormalizedSliderPosition: 0)
        let valueBeforeTap = progress.value as? String
        let chaptersList = app.descendants(matching: .any)["chapters.list"]
        let origin = progress.coordinate(withNormalizedOffset: .zero)

        origin.withOffset(CGVector(dx: 11, dy: 13)).tap()
        XCTAssertFalse(chaptersList.waitForExistence(timeout: 2))

        origin.withOffset(CGVector(dx: progress.frame.width * 0.6, dy: 13)).tap()
        XCTAssertTrue(chaptersList.waitForExistence(timeout: 5))
        let closeChapters = app.buttons["chapters.close"]
        XCTAssertTrue(closeChapters.waitForExistence(timeout: 5))
        XCTAssertEqual(progress.value as? String, valueBeforeTap)
        closeChapters.tap()
        XCTAssertTrue(app.buttons["player.chapters"].waitForExistence(timeout: 5))
    }

    private func elapsedSeconds(of progress: XCUIElement) throws -> Int {
        let value = try XCTUnwrap(progress.value as? String)
        let elapsed = try XCTUnwrap(value.components(separatedBy: " of ").first)
        return try elapsed.split(separator: ":").reduce(0) { total, part in
            total * 60 + (try XCTUnwrap(Int(part)))
        }
    }

    @MainActor
    func testMissingArtworkUsesFallbackInPreparedSnapshot() throws {
        launch(scenario: "missingArtwork")

        openPlayer()
        // The player's artwork floats above the player container for the open/close morph, and the
        // mini player keeps its own placeholder, so pick the large one.
        let placeholders = app.descendants(matching: .any).matching(identifier: "artwork.placeholder")
        XCTAssertTrue(placeholders.element(boundBy: 1).waitForExistence(timeout: 5))
        let artwork = try XCTUnwrap(placeholders.allElementsBoundByIndex.max { $0.frame.width < $1.frame.width })
        XCTAssertGreaterThan(artwork.frame.width, 100)
        XCTAssertEqual(artwork.value as? String, "Unavailable")
    }

    /// The title's pixels change while it scrolls; a stopped marquee renders the same frame every time.
    @MainActor
    private func isScrolling(_ title: XCUIElement) -> Bool {
        let first = title.screenshot().pngRepresentation
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            if title.screenshot().pngRepresentation != first { return true }
        }
        return false
    }

    @MainActor
    @discardableResult
    private func openMoreActions() -> XCUIElement {
        let player = openPlayer()
        let more = app.buttons["player.more"]
        reveal(more, in: player)
        more.tap()
        XCTAssertTrue(app.buttons["player.markPlayed"].waitForExistence(timeout: 5))
        return more
    }

    /// Leaves a page the player pushed; the player itself is already minimized.
    @MainActor
    private func goBack() {
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let back = bar.buttons["BackButton"]
        (back.exists ? back : bar.buttons.firstMatch).tap()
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
