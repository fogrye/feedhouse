import XCTest

final class QueueUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testPlayerQueueExpandsInlineAndClosesWithoutDismissingPlayer() {
        launch(scenario: "populated")

        let player = openPlayer()
        let playerQueue = app.buttons["player.queue"]
        reveal(playerQueue, in: player)
        playerQueue.tap()

        let queue = app.descendants(matching: .any)["player.queue.expanded"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let clear = app.buttons["player.queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertEqual(clear.label, "Clear")
        XCTAssertTrue(player.exists)
        XCTAssertFalse(app.sheets.element.exists)
        for control in [
            app.buttons["player.playPause"],
            app.buttons["player.skipBackward"],
            app.buttons["player.skipForward"],
            playerQueue,
            app.buttons["player.more"]
        ] {
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            XCTAssertTrue(control.isHittable)
        }
        let expandedAppearance = XCTAttachment(screenshot: app.screenshot())
        expandedAppearance.name = "Expanded player queue"
        expandedAppearance.lifetime = .keepAlways
        add(expandedAppearance)

        clear.tap()
        let confirmClear = app.buttons["queue.clear.confirm"].firstMatch
        XCTAssertTrue(confirmClear.waitForExistence(timeout: 5))
        confirmClear.tap()
        XCTAssertTrue(app.images["queue.empty"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["queue.close"].isHittable)
        XCTAssertTrue(playerQueue.isHittable)

        playerQueue.tap()
        XCTAssertTrue(queue.waitForNonExistence(timeout: 5))
        XCTAssertTrue(player.waitForExistence(timeout: 5))

    }

    @MainActor
    func testNextControlStartsSelectedEpisodeAndQueuesInterruptedEpisodeFirst() {
        launch(scenario: "populated")
        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let nextControls = queue.buttons.matching(identifier: "queue.playQueued")
        XCTAssertEqual(nextControls.count, 2)
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.label.contains("First Coordinates"))
        nextControls.element(boundBy: 1).tap()
        XCTAssertTrue(miniPlayer.label.contains("Third Horizon"))
        let interruptedRow = queue.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(interruptedRow.waitForExistence(timeout: 5))
        XCTAssertEqual(interruptedRow.value as? String, "Position 1 of 2")
        XCTAssertEqual(nextControls.count, 2)
    }

    @MainActor
    func testSelectingQueuedEpisodeKeepsExpandedPlayerShowingNewEpisode() {
        launch(scenario: "populated")
        let player = openPlayer()
        let queueButton = app.buttons["player.queue"]
        reveal(queueButton, in: player)
        queueButton.tap()
        let queue = app.descendants(matching: .any)["player.queue.expanded"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let second = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-002")
        ).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.tap()
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Second Bearings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.playPause"].isHittable)
    }

    @MainActor
    func testTappingCurrentEpisodeAnywhereClosesQueueWithoutNavigating() {
        launch(scenario: "populated")

        let player = openPlayer()
        let queueButton = app.buttons["player.queue"]
        reveal(queueButton, in: player)
        let expanded = app.descendants(matching: .any)["player.queue.expanded"]
        let close = app.buttons["queue.close"]
        let tapLocations: [(String, CGFloat, CGFloat)] = [
            ("artwork", 0.12, 0.5),
            ("title", 0.35, 0.35),
            ("podcast", 0.35, 0.7),
            ("whitespace", 0.75, 0.5),
            ("chevron", 0.92, 0.5)
        ]

        for (region, x, y) in tapLocations {
            queueButton.tap()
            XCTAssertTrue(expanded.waitForExistence(timeout: 5), region)
            XCTAssertTrue(close.isHittable, region)
            XCTAssertEqual(close.label, "Close Up Next")
            close.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            XCTAssertTrue(expanded.waitForNonExistence(timeout: 5), region)
            XCTAssertTrue(player.exists, region)
            XCTAssertTrue(queueButton.isHittable, region)
        }
    }

    @MainActor
    func testTappingCurrentEpisodeAnywhereClosesChaptersWithoutNavigating() {
        launch(scenario: "playerChapters")

        let player = openPlayer()
        let chapterButton = app.buttons["player.chapters"]
        let expanded = app.descendants(matching: .any)["player.chapters.expanded"]
        let close = app.buttons["chapters.close"]
        let tapLocations: [(String, CGFloat, CGFloat)] = [
            ("artwork", 0.12, 0.5),
            ("title", 0.35, 0.35),
            ("podcast", 0.35, 0.7),
            ("whitespace", 0.75, 0.5),
            ("chevron", 0.92, 0.5)
        ]

        for (region, x, y) in tapLocations {
            chapterButton.tap()
            XCTAssertTrue(expanded.waitForExistence(timeout: 5), region)
            XCTAssertTrue(close.isHittable, region)
            XCTAssertEqual(close.label, "Close Chapters")
            close.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            XCTAssertTrue(expanded.waitForNonExistence(timeout: 5), region)
            XCTAssertTrue(player.exists, region)
            XCTAssertTrue(chapterButton.isHittable, region)
        }
    }

    @MainActor
    func testEmptyExpandedQueueCentersMessageAboveControls() {
        launch(scenario: "playerPaused")

        let player = openPlayer()
        let queueButton = app.buttons["player.queue"]
        reveal(queueButton, in: player)
        queueButton.tap()

        let emptyIcon = app.images["queue.empty"]
        let emptyTitle = app.staticTexts["Up Next Is Empty"]
        let emptySubtitle = app.staticTexts["Episodes you add will appear here."]
        XCTAssertTrue(emptyIcon.waitForExistence(timeout: 5))
        XCTAssertTrue(emptyTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(emptySubtitle.waitForExistence(timeout: 5))
        let header = app.staticTexts["Up Next"].firstMatch
        let seekBar = app.sliders["player.progress"]
        let controls = app.buttons["player.playPause"]
        let dock = app.buttons["player.more"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(seekBar.waitForExistence(timeout: 5))
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["queue.close"].isHittable)
        let availableMidY = (header.frame.maxY + seekBar.frame.minY) / 2
        let emptyMidY = (emptyIcon.frame.minY + emptySubtitle.frame.maxY) / 2
        XCTAssertLessThan(abs(emptyMidY - availableMidY), 45)
        XCTAssertLessThan(seekBar.frame.maxY, controls.frame.minY)
        let headerY = header.frame.minY
        let seekBarY = seekBar.frame.minY
        let controlsY = controls.frame.minY
        let dockY = dock.frame.minY
        player.swipeUp()
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 2)
        XCTAssertEqual(seekBar.frame.minY, seekBarY, accuracy: 2)
        XCTAssertEqual(controls.frame.minY, controlsY, accuracy: 2)
        XCTAssertEqual(dock.frame.minY, dockY, accuracy: 2)

        XCTAssertFalse(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertFalse(app.buttons["player.description"].exists)

        guard let initialProgress = seekBar.value as? String else {
            return XCTFail("Expanded queue seek bar should expose its playback position.")
        }
        seekBar.adjust(toNormalizedSliderPosition: 0.5)
        XCTAssertNotEqual(seekBar.value as? String, initialProgress)

        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "Centered empty player queue"
        appearance.lifetime = .keepAlways
        add(appearance)
    }

    @MainActor
    func testChapterHeaderAndCurrentEpisodeStayVisibleWhileRowsScroll() {
        launch(scenario: "playerChapters")

        let player = openPlayer()
        let chapterButton = app.buttons["player.chapters"]
        XCTAssertTrue(chapterButton.waitForExistence(timeout: 5))
        chapterButton.tap()

        let rows = app.descendants(matching: .any)["chapters.list"]
        XCTAssertTrue(rows.waitForExistence(timeout: 5))
        let header = app.staticTexts["Chapters"]
        let activeChapter = app.staticTexts["chapters.activeCount"]
        let close = app.buttons["chapters.close"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(activeChapter.waitForExistence(timeout: 5))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(activeChapter.label, "3 of 6")
        let headerFrame = header.frame
        let activeChapterFrame = activeChapter.frame
        let closeFrame = close.frame
        rows.swipeUp()
        rows.swipeUp()

        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(activeChapter.isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(header.frame.minY, headerFrame.minY, accuracy: 2)
        XCTAssertEqual(activeChapter.frame.minY, activeChapterFrame.minY, accuracy: 2)
        XCTAssertEqual(close.frame.minY, closeFrame.minY, accuracy: 2)
        XCTAssertGreaterThan(rows.frame.minY, activeChapter.frame.maxY)
        let seekBar = app.sliders["player.progress"]
        let controls = app.buttons["player.playPause"]
        let dock = app.buttons["player.more"]
        XCTAssertTrue(seekBar.waitForExistence(timeout: 5))
        XCTAssertTrue(controls.waitForExistence(timeout: 5))
        XCTAssertTrue(dock.waitForExistence(timeout: 5))
        XCTAssertLessThan(rows.frame.maxY, seekBar.frame.minY)
        XCTAssertLessThan(seekBar.frame.maxY, controls.frame.minY)
        XCTAssertFalse(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertFalse(app.buttons["player.description"].exists)
        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "Pinned chapter heading after scrolling"
        appearance.lifetime = .keepAlways
        add(appearance)
        let distantChapter = app.buttons["player.chapter.5"]
        for _ in 0 ..< 5 where !distantChapter.isHittable {
            rows.swipeUp()
        }
        let chapterIsHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: distantChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chapterIsHittable], timeout: 5), .completed)
        distantChapter.tap()
        XCTAssertEqual(app.sliders["player.progress"].value as? String, "27:20 of 32:59")
        let chapterPicker = app.buttons["player.chapters"]
        XCTAssertTrue(chapterPicker.waitForExistence(timeout: 5))
        XCTAssertTrue(chapterPicker.label.contains("6 of 6"))
        for _ in 0 ..< 5 where !chapterPicker.isHittable {
            player.swipeDown()
        }
        XCTAssertTrue(chapterPicker.isHittable)
        chapterPicker.tap()
        let reopenedActiveChapter = app.staticTexts["chapters.activeCount"]
        XCTAssertTrue(reopenedActiveChapter.waitForExistence(timeout: 5))
        XCTAssertEqual(reopenedActiveChapter.label, "6 of 6")
        XCTAssertFalse(app.buttons["player.chapters"].exists)
        XCTAssertFalse(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertFalse(app.buttons["player.description"].exists)
    }



    @MainActor
    func testManyChapterPickerKeepsActiveCountPinnedWhileScrolling() {
        app.launchArguments = ["--podknot-many-chapters"]
        launch(scenario: "playerChapters")

        _ = openPlayer()
        let chapterButton = app.buttons["player.chapters"]
        XCTAssertTrue(chapterButton.waitForExistence(timeout: 5))
        chapterButton.tap()

        let rows = app.descendants(matching: .any)["chapters.list"]
        XCTAssertTrue(rows.waitForExistence(timeout: 5))
        let header = app.staticTexts["Chapters"]
        let activeChapter = app.staticTexts["chapters.activeCount"]
        let close = app.buttons["chapters.close"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(activeChapter.waitForExistence(timeout: 5))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(activeChapter.label, "10 of 24")
        let headerY = header.frame.minY
        let activeChapterY = activeChapter.frame.minY
        let closeY = close.frame.minY

        let selectedChapter = app.buttons["player.chapter.9"]
        XCTAssertTrue(selectedChapter.waitForExistence(timeout: 5))
        let selectedChapterIsHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: selectedChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [selectedChapterIsHittable], timeout: 5), .completed)
        let selectedAppearance = XCTAttachment(screenshot: app.screenshot())
        selectedAppearance.name = "24 chapter picker selected marker"
        selectedAppearance.lifetime = .keepAlways
        add(selectedAppearance)

        let firstChapter = app.buttons["player.chapter.0"]
        for _ in 0 ..< 20 where !firstChapter.isHittable {
            rows.swipeDown()
            XCTAssertTrue(app.descendants(matching: .any)["player.nowPlaying"].exists)
        }
        let firstChapterIsHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: firstChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [firstChapterIsHittable], timeout: 5), .completed)
        rows.swipeDown()
        rows.swipeDown()
        let topAppearance = XCTAttachment(screenshot: app.screenshot())
        topAppearance.name = "24 chapter picker at first row"
        topAppearance.lifetime = .keepAlways
        add(topAppearance)

        let lastChapter = app.buttons["player.chapter.23"]
        for _ in 0 ..< 20 where !lastChapter.isHittable {
            rows.swipeUp()
        }
        let lastChapterIsHittable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: lastChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [lastChapterIsHittable], timeout: 5), .completed)
        rows.swipeUp()
        rows.swipeUp()
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(activeChapter.isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 2)
        XCTAssertEqual(activeChapter.frame.minY, activeChapterY, accuracy: 2)
        XCTAssertEqual(close.frame.minY, closeY, accuracy: 2)
        XCTAssertFalse(app.buttons["player.chapters"].exists)
        XCTAssertFalse(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertFalse(app.buttons["player.description"].exists)
        XCTAssertEqual(activeChapter.label, "10 of 24")

        let appearance = XCTAttachment(screenshot: app.screenshot())
        appearance.name = "24 chapter picker after scrolling"
        appearance.lifetime = .keepAlways
        add(appearance)
    }
    @MainActor
    func testExpandedQueueScrollsDownWithoutMinimizingAndGrabberStillDrags() {
        app.launchArguments = ["--podknot-scroll-queue"]
        launch(scenario: "populated")

        let player = openPlayer()
        let queueButton = app.buttons["player.queue"]
        reveal(queueButton, in: player)
        queueButton.tap()

        let rows = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(rows.waitForExistence(timeout: 5))
        let header = app.staticTexts["Up Next"].firstMatch
        let close = app.buttons["queue.close"]
        let clear = app.buttons["player.queue.clear"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        let headerY = header.frame.minY
        let closeY = close.frame.minY
        let clearY = clear.frame.minY
        let rowsY = rows.frame.minY
        let last = queueEpisode(named: "Fixture Episode 9", in: rows)
        for _ in 0 ..< 12 where !last.isHittable {
            rows.swipeUp()
        }
        XCTAssertTrue(last.isHittable)
        rows.swipeUp()
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(clear.isHittable)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 2)
        XCTAssertEqual(close.frame.minY, closeY, accuracy: 2)
        XCTAssertEqual(clear.frame.minY, clearY, accuracy: 2)
        XCTAssertEqual(rows.frame.minY, rowsY, accuracy: 2)
        XCTAssertGreaterThan(rows.frame.minY, header.frame.maxY)
        let pinnedAppearance = XCTAttachment(screenshot: app.screenshot())
        pinnedAppearance.name = "Pinned expanded queue after scrolling"
        pinnedAppearance.lifetime = .keepAlways
        add(pinnedAppearance)
        let first = queueEpisode(named: "Second Bearings", in: rows)
        for _ in 0 ..< 12 where !first.isHittable {
            rows.swipeDown()
            XCTAssertTrue(player.exists)
        }
        XCTAssertTrue(first.isHittable)
        rows.swipeDown()
        XCTAssertTrue(player.exists)
        XCTAssertTrue(header.isHittable)
        XCTAssertTrue(close.isHittable)
        XCTAssertTrue(clear.isHittable)
        XCTAssertEqual(header.frame.minY, headerY, accuracy: 2)
        XCTAssertEqual(close.frame.minY, closeY, accuracy: 2)
        XCTAssertEqual(clear.frame.minY, clearY, accuracy: 2)

        let grabber = app.buttons["player.grabber"]
        XCTAssertTrue(grabber.isHittable)
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 500)))
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testExpandedChapterTimesFollowDurationDisplayStyle() {
        for (styleFlag, fourthTime, fifthTime) in [
            ("--podknot-hours-duration", "1:11:11", "10:11:00"),
            ("--podknot-minutes-duration", "71:11", "611:00")
        ] {
            app.launchArguments = ["--podknot-long-chapter-times", styleFlag]
            launch(scenario: "playerChapters")

            _ = openPlayer()
            let chapterButton = app.buttons["player.chapters"]
            XCTAssertTrue(chapterButton.waitForExistence(timeout: 5))
            chapterButton.tap()

            let rows = app.descendants(matching: .any)["chapters.list"]
            XCTAssertTrue(rows.waitForExistence(timeout: 5))
            let fourth = app.buttons["player.chapter.4"]
            let fifth = app.buttons["player.chapter.5"]
            XCTAssertTrue(fourth.waitForExistence(timeout: 5))
            XCTAssertEqual(fourth.label, "Chapter 5, Returning home, \(fourthTime)")
            for _ in 0 ..< 6 where !fifth.isHittable {
                rows.swipeUp()
            }
            XCTAssertTrue(fifth.isHittable)
            XCTAssertEqual(fifth.label, "Chapter 6, Closing notes, \(fifthTime)")
        }
    }

    @MainActor
    func testExpandedPlayerQueueSwipesPlayedAndRemove() {
        launch(scenario: "populated")

        let player = openPlayer()
        let playerQueue = app.buttons["player.queue"]
        reveal(playerQueue, in: player)
        playerQueue.tap()

        XCTAssertTrue(app.descendants(matching: .any)["player.queue.expanded"].waitForExistence(timeout: 5))
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))

        let second = queueEpisode(named: "Second Bearings", in: queue)
        let third = queueEpisode(named: "Third Horizon", in: queue)
        reveal(second, in: queue)
        second.swipeRight()
        let played = app.buttons["queue.markPlayed"]
        XCTAssertTrue(played.waitForExistence(timeout: 5))
        played.tap()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
        assertQueue(["atlas-003"], on: .expandedPlayer)

        reveal(third, in: queue)
        third.swipeLeft()
        let remove = app.buttons["queue.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(third.waitForNonExistence(timeout: 5))
        assertQueue([], on: .expandedPlayer)
    }

    @MainActor
    func testUpNextShowsOnlyUpcomingEpisodesAndSupportsEditing() {
        launch(scenario: "populated")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Second Bearings", in: queue).waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).waitForExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "First Coordinates", in: queue).waitForNonExistence(timeout: 5))

        let reorder = app.buttons["queue.reorder"]
        XCTAssertTrue(reorder.waitForExistence(timeout: 5))
        reorder.tap()
        XCTAssertTrue(app.buttons["queue.edit.cancel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["queue.edit.done"].waitForExistence(timeout: 5))
        app.buttons["queue.edit.cancel"].tap()
    }

    @MainActor
    func testClearQueueRequiresConfirmationAndKeepsCurrentPlaybackInDock() {
        launch(scenario: "populated")

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        let more = app.buttons["queue.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()

        let clear = app.buttons["queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let confirm = app.buttons["queue.clear.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player.mini"].label.contains("First Coordinates"))
        XCTAssertTrue(queueEpisode(named: "First Coordinates", in: queue).waitForNonExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Second Bearings", in: queue).waitForNonExistence(timeout: 5))
        XCTAssertTrue(queueEpisode(named: "Third Horizon", in: queue).waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func openPlayer() -> XCUIElement {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        miniPlayer.tap()

        let player = app.descendants(matching: .any)["player.nowPlaying"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        return player
    }

    @MainActor
    private func queueEpisode(named title: String, in queue: XCUIElement) -> XCUIElement {
        queue.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title))
            .firstMatch
    }

    @MainActor
    private func reveal(_ control: XCUIElement, in scrollable: XCUIElement) {
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 {
            if control.isHittable {
                return
            }
            scrollable.swipeUp()
        }
        XCTAssertTrue(control.isHittable)
    }
}
