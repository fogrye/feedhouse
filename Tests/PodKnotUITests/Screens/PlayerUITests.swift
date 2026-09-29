import XCTest

final class PlayerUITests: PodKnotUITestCase, @unchecked Sendable {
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
    func testPlayAtZeroRemainingStartsQueuedEpisodeWithoutClosingPlayer() {
        app.launchArguments.append("--podknot-near-end")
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
        XCTAssertEqual(play.label, "Pause")
    }

    @MainActor
    func testForwardAtZeroRemainingStartsQueuedEpisode() {
        app.launchArguments.append("--podknot-near-end")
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
        description.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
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
        let totalDurationAppearance = XCTAttachment(screenshot: app.screenshot())
        totalDurationAppearance.name = "Player total duration after time-label tap"
        totalDurationAppearance.lifetime = .keepAlways
        add(totalDurationAppearance)

        launch(scenario: "playerPaused", resetState: false)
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
        let descriptionAppearance = XCTAttachment(screenshot: app.screenshot())
        descriptionAppearance.name = "Player episode description without arrow"
        descriptionAppearance.lifetime = .keepAlways
        add(descriptionAppearance)
        description.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.1)).tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["episode.notes"].label.contains("final coordinates"))

        launch(scenario: "playerPaused")
        let reopenedPlayer = openPlayer()
        let reopenedDescription = app.buttons["player.description"]
        reveal(reopenedDescription, in: reopenedPlayer)
        reopenedDescription.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.1)).tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlayerChapterPickerSelectsAChapterAndSeeksPlayback() {
        launch(scenario: "playerChapters")

        _ = openPlayer()
        let chapterPicker = app.buttons["player.chapters"]
        XCTAssertTrue(chapterPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(chapterPicker.label.contains("3 of 6"))
        chapterPicker.tap()

        let chapterList = app.descendants(matching: .any)["chapters.list"]
        XCTAssertTrue(chapterList.waitForExistence(timeout: 5))
        let activeChapter = app.staticTexts["chapters.activeCount"]
        XCTAssertTrue(activeChapter.waitForExistence(timeout: 5))
        XCTAssertEqual(activeChapter.label, "3 of 6")
        XCTAssertFalse(app.buttons["player.chapters"].exists)
        XCTAssertFalse(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertFalse(app.buttons["player.description"].exists)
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
        let expandedAppearance = XCTAttachment(screenshot: app.screenshot())
        expandedAppearance.name = "Expanded player chapter picker"
        expandedAppearance.lifetime = .keepAlways
        add(expandedAppearance)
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
        let normalPlayerAppearance = XCTAttachment(screenshot: app.screenshot())
        normalPlayerAppearance.name = "Normal player after chapter selection"
        normalPlayerAppearance.lifetime = .keepAlways
        add(normalPlayerAppearance)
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
        let detailTitle = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(detailTitle.label, "Atlas Signals")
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
        let menuAppearance = XCTAttachment(screenshot: app.screenshot())
        menuAppearance.name = "Sleep menu covering moon control"
        menuAppearance.lifetime = .keepAlways
        add(menuAppearance)
        app.buttons["player.queue"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertFalse(app.buttons["player.sleep.15"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["player.queue.expanded"].exists)
        timer.tap()
        XCTAssertTrue(app.buttons["player.sleep.chapter"].waitForExistence(timeout: 5))
        app.buttons["player.sleep.chapter"].tap()
        XCTAssertEqual(timer.label, "Sleep at end of chapter")

        timer.tap()
        XCTAssertTrue(app.buttons["player.sleep.cancel"].waitForExistence(timeout: 5))
        app.buttons["player.sleep.15"].tap()
        XCTAssertEqual(timer.label, "Sleep timer active")
        let activeAppearance = XCTAttachment(screenshot: app.screenshot())
        activeAppearance.name = "Active full moon countdown"
        activeAppearance.lifetime = .keepAlways
        add(activeAppearance)
        timer.tap()
        XCTAssertEqual(app.buttons["player.sleep.cancel"].label, "Cancel timer")
        let cancellationMenu = XCTAttachment(screenshot: app.screenshot())
        cancellationMenu.name = "Red cancel timer action"
        cancellationMenu.lifetime = .keepAlways
        add(cancellationMenu)
        app.buttons["player.sleep.cancel"].tap()
        XCTAssertEqual(timer.label, "Sleep timer")

        launch(scenario: "playerPaused")
        let noChaptersPlayer = openPlayer()
        let noChaptersTimer = app.buttons["player.sleepTimer"]
        reveal(noChaptersTimer, in: noChaptersPlayer)
        noChaptersTimer.tap()
        XCTAssertTrue(app.buttons["player.sleep.episode"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["player.sleep.chapter"].exists)
    }

    @MainActor
    func testSleepMenuFullCellsAndDragSelectTheReleaseTarget() {
        launch(scenario: "playerChapters")
        let player = openPlayer()
        let timer = app.buttons["player.sleepTimer"]
        reveal(timer, in: player)

        timer.tap()
        let thirty = app.buttons["player.sleep.30"]
        XCTAssertTrue(thirty.waitForExistence(timeout: 5))
        thirty.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertEqual(timer.label, "Sleep timer active")

        timer.tap()
        let fifteen = app.buttons["player.sleep.15"]
        let episode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        let start = fifteen.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = episode.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.4, thenDragTo: end)
        XCTAssertEqual(timer.label, "Sleep at end of episode")
        XCTAssertFalse(app.buttons["player.sleep.15"].exists)
        timer.tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        let highlightedMenu = XCTAttachment(screenshot: app.screenshot())
        highlightedMenu.name = "Selected episode cell and equal chapter boundaries"
        highlightedMenu.lifetime = .keepAlways
        add(highlightedMenu)

        app.buttons["player.sleep.chapter"]
            .coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        XCTAssertEqual(timer.label, "Sleep at end of chapter")
        timer.tap()
        let chapterMenu = XCTAttachment(screenshot: app.screenshot())
        chapterMenu.name = "Selected chapter cell within equal bounds"
        chapterMenu.lifetime = .keepAlways
        add(chapterMenu)

        launch(scenario: "playerPaused")
        let noChaptersPlayer = openPlayer()
        let noChaptersTimer = app.buttons["player.sleepTimer"]
        reveal(noChaptersTimer, in: noChaptersPlayer)
        noChaptersTimer.tap()
        let onlyEpisode = app.buttons["player.sleep.episode"]
        XCTAssertTrue(onlyEpisode.waitForExistence(timeout: 5))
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
        let hoursMenu = XCTAttachment(screenshot: app.screenshot())
        hoursMenu.name = "Sleep timer with hours display"
        hoursMenu.lifetime = .keepAlways
        add(hoursMenu)
        episode.tap()
        XCTAssertEqual(app.buttons["player.playPause"].frame.midX, playCenter, accuracy: 1)
        XCTAssertGreaterThanOrEqual(timer.frame.minX, app.buttons["player.skipForward"].frame.maxX)
        XCTAssertLessThanOrEqual(timer.frame.maxX, player.frame.maxX)
        let hoursTimer = XCTAttachment(screenshot: app.screenshot())
        hoursTimer.name = "Active sleep timer with hours display"
        hoursTimer.lifetime = .keepAlways
        add(hoursTimer)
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
        let halfSpeedTimer = XCTAttachment(screenshot: app.screenshot())
        halfSpeedTimer.name = "End-of-episode sleep estimate at half speed"
        halfSpeedTimer.lifetime = .keepAlways
        add(halfSpeedTimer)

        speed.tap()
        let normalSpeed = app.menuItems["1×"]
        XCTAssertTrue(normalSpeed.waitForExistence(timeout: 5))
        normalSpeed.tap()
        let normalSpeedTimer = XCTAttachment(screenshot: app.screenshot())
        normalSpeedTimer.name = "End-of-episode sleep estimate after changing to normal speed"
        normalSpeedTimer.lifetime = .keepAlways
        add(normalSpeedTimer)
        timer.tap()
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        XCTAssertTrue(episode.label.contains("21 min left"), episode.label)
    }

    @MainActor
    func testChapterSeekbarDisplaysActiveChapterAndSeeks() {
        launch(scenario: "playerChapters")

        let player = openPlayer()
        let chapterCount = app.buttons["player.chapters"]
        XCTAssertTrue(chapterCount.waitForExistence(timeout: 5))
        XCTAssertTrue(chapterCount.label.contains("3 of 6"))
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
        let status = app.staticTexts["player.status"]
        reveal(status, in: bufferingPlayer)
        XCTAssertEqual(status.label, "Buffering")
        let bufferingControl = app.buttons["player.playPause"]
        reveal(bufferingControl, in: bufferingPlayer)
        XCTAssertEqual(bufferingControl.label, "Pause")
        bufferingControl.tap()
        XCTAssertTrue(status.waitForNonExistence(timeout: 5))
        XCTAssertEqual(bufferingControl.label, "Play")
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
    func testMissingArtworkUsesFallbackInPreparedSnapshot() throws {
        launch(scenario: "missingArtwork")

        _ = openPlayer()
        // The player's artwork floats above the player container for the open/close morph, and the
        // mini player keeps its own placeholder, so pick the large one.
        let placeholders = app.descendants(matching: .any).matching(identifier: "artwork.placeholder")
        XCTAssertTrue(placeholders.element(boundBy: 1).waitForExistence(timeout: 5))
        let artwork = try XCTUnwrap(placeholders.allElementsBoundByIndex.max { $0.frame.width < $1.frame.width })
        XCTAssertGreaterThan(artwork.frame.width, 100)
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
