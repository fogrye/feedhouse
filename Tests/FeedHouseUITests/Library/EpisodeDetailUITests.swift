import XCTest

final class EpisodeDetailUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testBaselineEpisodeDetail() {
        launch(scenario: "populated")
        openLibraryEpisode(named: "First Coordinates")
        let primaryAction = app.buttons["episode.play"]
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 5))

        let about = app.staticTexts["ABOUT THIS EPISODE"]
        scrollToHittable(about)

        let unavailable = app.descendants(matching: .any)["episode.noChapters"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertEqual(unavailable.label, "Chapters aren’t available for this episode.")

        let renderedNotes = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "episode.notes", "first dispatch")
        ).firstMatch
        XCTAssertTrue(renderedNotes.waitForExistence(timeout: 5))
        let collapsedHeight = renderedNotes.frame.height
        renderedNotes.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.12)).tap()
        let showLess = app.buttons["Show less"]
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        let expandedNotes = app.staticTexts["episode.notes"]
        XCTAssertGreaterThan(expandedNotes.frame.height, collapsedHeight)
        showLess.tap()

        let showMore = app.buttons["Show more"]
        XCTAssertTrue(showMore.waitForExistence(timeout: 5))
        showMore.tap()
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        let fieldNotes = app.links["Atlas field notes"]
        scrollToHittable(fieldNotes)
        fieldNotes.tap()
        app.activate()
        XCTAssertTrue(showLess.waitForExistence(timeout: 5))
        XCTAssertTrue(fieldNotes.isHittable)
        scrollToHittable(unavailable)

        XCTAssertFalse(app.staticTexts["Episode Website"].exists)
    }

    /// Chapters are made on the device from the transcript once it is opened, and episode details say so. Run it on a phone (`scripts/device.py test EpisodeDetailUITests/testTranscriptGivesChaptersWithANote`): the
    /// simulator can't compile Apple's text embedding model.
    @MainActor
    func testTranscriptGivesChaptersWithANote() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("The simulator can't compile Apple's text embedding model; run this on a phone.")
        #else
        app.launchArguments.append("--feedhouse-topic-transcript")
        launch(scenario: "populated")
        openLibraryEpisode(named: "First Coordinates")
        let unavailable = app.descendants(matching: .any)["episode.noChapters"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))

        let transcript = app.buttons["episode.transcript"]
        scrollToHittable(transcript)
        transcript.tap()
        XCTAssertTrue(app.descendants(matching: .any)["transcript.paragraph.0"].waitForExistence(timeout: 10))
        let bar = app.navigationBars.firstMatch
        (bar.buttons["BackButton"].exists ? bar.buttons["BackButton"] : bar.buttons.firstMatch).tap()

        let note = app.staticTexts["episode.chapters.madeFromTranscript"]
        // Embedding twenty minutes and titling four chapters takes seconds; the first run may download a model.
        XCTAssertTrue(note.waitForExistence(timeout: 120))
        XCTAssertEqual(note.label, "Made on this iPhone from the transcript")
        XCTAssertFalse(unavailable.exists)
        for index in 0 ..< 4 {
            XCTAssertTrue(app.buttons["episode.chapter.\(index)"].exists, "chapter \(index)")
        }
        XCTAssertFalse(app.buttons["episode.chapter.4"].exists)
        scrollToHittable(note)
        attachScreenshot(named: "Chapters made from the transcript")
        #endif
    }

    @MainActor
    func testUnplayedEpisodeCardShowsFullDurationAndPlays() {
        launch(scenario: "populated")
        openLibraryEpisode(named: "Second Bearings")
        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.value as? String, "24 min")
        attachScreenshot(named: "Episode playback card unplayed")
        play.tap()
        XCTAssertTrue(app.buttons["player.mini"].wait(for: \.label, toEqual: "Second Bearings, Atlas Signals", timeout: 5))
    }

    @MainActor
    func testEpisodeCardShowsPauseOnceItsEpisodeStartsPlaying() {
        launch(scenario: "populated")
        openLibraryEpisode(named: "Second Bearings")
        let card = app.buttons["episode.play"]
        XCTAssertTrue(card.wait(for: \.label, toEqual: "Play Episode", timeout: 5))
        card.tap()
        XCTAssertTrue(app.buttons["player.mini.playPause"].wait(for: \.label, toEqual: "Pause", timeout: 5))
        // The opened episode is now current and playing, so its card offers Pause.
        XCTAssertTrue(card.wait(for: \.label, toEqual: "Pause Episode", timeout: 5))
    }

    @MainActor
    func testEpisodeInfoDecodesEscapedEntitiesInsideWrappingParagraph() {
        app.launchArguments.append("--feedhouse-episode-wrapped-entities")
        launch(scenario: "populated")
        openLibraryEpisode(named: "First Coordinates")

        let notes = app.staticTexts["episode.notes"]
        scrollToHittable(notes)
        XCTAssertTrue(notes.label.contains("Stories about our lives and yours."))
        XCTAssertFalse(notes.label.contains("&nbsp;"))
        XCTAssertTrue(app.links["field notes"].exists)
        attachScreenshot(named: "Episode info decodes wrapped HTML entities")
    }

    @MainActor
    func testEpisodePlaybackCardShowsRemainingTimeAndPauseState() {
        launch(scenario: "playerPaused")
        openLibraryEpisode(named: "First Coordinates")

        let card = app.buttons["episode.play"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertEqual(card.value as? String, "21 min left")
        XCTAssertEqual(card.label, "Resume Episode")
        attachScreenshot(named: "Episode playback card paused")

        let transport = app.buttons["player.mini.playPause"]
        card.tap()
        XCTAssertTrue(transport.wait(for: \.label, toEqual: "Pause", timeout: 5))
        XCTAssertTrue(card.wait(for: \.label, toEqual: "Pause Episode", timeout: 5))
        XCTAssertEqual(card.value as? String, "21 min left")
        attachScreenshot(named: "Episode playback card playing")

        card.tap()
        XCTAssertTrue(transport.wait(for: \.label, toEqual: "Play", timeout: 5))
        XCTAssertTrue(card.wait(for: \.label, toEqual: "Resume Episode", timeout: 5))
        XCTAssertEqual(card.value as? String, "21 min left")

        // The current episode's card stops counting down once it is played (texts: EpisodeDetailViewModelTests).
        markPlayed()
        let fullDuration = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "33 min"), object: card
        )
        XCTAssertEqual(XCTWaiter.wait(for: [fullDuration], timeout: 5), .completed)
        attachScreenshot(named: "Episode playback card played")
    }

    @MainActor
    func testEpisodeMoreAddsToUpNext() {
        launch(scenario: "alreadyFollowing")
        openLibraryEpisode(named: "First Coordinates")

        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let addToUpNext = app.buttons["episode.addToUpNext"]
        XCTAssertTrue(addToUpNext.waitForExistence(timeout: 5))
        addToUpNext.tap()

        more.tap()
        XCTAssertTrue(app.buttons["episode.removeFromUpNext"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testEpisodeMoreMarkPlayedOffersPlayAgainInPodcastRow() {
        launch(scenario: "alreadyFollowing")
        openLibraryEpisode(named: "First Coordinates")
        markPlayed()

        let episodeInfo = app.navigationBars.firstMatch
        let back = episodeInfo.buttons["BackButton"].exists
            ? episodeInfo.buttons["BackButton"]
            : episodeInfo.buttons.firstMatch
        back.tap()
        let rowReplay = app.buttons["Play from beginning First Coordinates"]
        XCTAssertTrue(rowReplay.waitForExistence(timeout: 5))
        rowReplay.tap()
        XCTAssertTrue(app.buttons["player.mini"].wait(for: \.label, toEqual: "First Coordinates, Atlas Signals", timeout: 5))
    }

    @MainActor
    func testEpisodeDetailShowsChaptersAtCurrentPlaybackPosition() {
        app.launchArguments.append("--feedhouse-long-chapter-times")
        app.launchArguments.append("--feedhouse-long-chapter-title")
        app.launchArguments.append("--feedhouse-hours-duration")
        launch(scenario: "playerChapters")
        openLibraryEpisode(named: "First Coordinates")
        XCTAssertFalse(app.navigationBars.firstMatch.staticTexts["Episode Info"].exists)

        let resume = app.buttons["episode.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))

        let chapters = app.staticTexts["CHAPTERS"]
        scrollToHittable(chapters)
        for index in 0 ..< 6 {
            XCTAssertTrue(app.descendants(matching: .any)["episode.chapter.\(index)"].waitForExistence(timeout: 5))
        }

        let activeChapter = app.descendants(matching: .any)["episode.chapter.2"]
        scrollToHittable(activeChapter)
        XCTAssertTrue(activeChapter.label.contains("10:50"))
        XCTAssertTrue(activeChapter.label.contains("Forest signals"))
        XCTAssertEqual(activeChapter.value as? String, "Playing")
        XCTAssertFalse(activeChapter.label.contains("Playing"))
        XCTAssertFalse(app.staticTexts["Playing"].exists)
        attachScreenshot(named: "Episode Info active chapter without visible Playing text")

        let oneHourChapter = app.descendants(matching: .any)["episode.chapter.4"]
        scrollToHittable(oneHourChapter)
        XCTAssertTrue(oneHourChapter.label.contains("1:11:11"))

        let tenHourChapter = app.descendants(matching: .any)["episode.chapter.5"]
        scrollToHittable(tenHourChapter)
        XCTAssertTrue(tenHourChapter.label.contains("10:11:00"))
        XCTAssertTrue(tenHourChapter.label.contains("Closing notes on the quiet signals we followed"))
        XCTAssertGreaterThan(tenHourChapter.frame.height, 60)
        XCTAssertLessThanOrEqual(tenHourChapter.frame.height, activeChapter.frame.height * 2)

        let nextChapter = app.descendants(matching: .any)["episode.chapter.3"]
        scrollToHittable(nextChapter)
        nextChapter.tap()
        let chapterSelected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "Playing"),
            object: nextChapter
        )
        XCTAssertEqual(XCTWaiter.wait(for: [chapterSelected], timeout: 5), .completed)
        XCTAssertNotEqual(activeChapter.value as? String, "Playing")
    }

    @MainActor
    func testBackgroundCheckpointRestoresPositionWithoutSyncAccount() {
        launch(
            scenario: "playerPaused",
            environment: ["FEEDHOUSE_UI_BACKGROUND_POSITION": "1111"]
        )
        // Pausing saves its own checkpoint, so only playback reads the engine position on backgrounding.
        let playPause = app.buttons["player.mini.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        playPause.tap()
        XCTAssertTrue(playPause.wait(for: \.label, toEqual: "Pause", timeout: 5))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        // The checkpoint is written asynchronously and nothing outside the app reports it: playing audio
        // keeps the app running in the background, so it never reaches the suspended state. Relaunching
        // terminates the app, so give the save time to land first, as iOS would before suspending it.
        Thread.sleep(forTimeInterval: 2)
        // A fresh launch without the background hook, so only the saved checkpoint can restore 18:31.
        launch(scenario: "playerPaused", resetState: false)
        openPlayer()
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "18:31 of 32:59"),
            object: progress
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
    }

    @MainActor
    private func markPlayed() {
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()
    }

    @MainActor
    private func scrollToHittable(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, in: app.scrollViews.firstMatch, file: file, line: line)
    }
}
