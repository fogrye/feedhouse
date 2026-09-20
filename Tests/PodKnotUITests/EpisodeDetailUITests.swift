import XCTest

final class EpisodeDetailUITests: PodKnotUITestCase {
    @MainActor
    func testBaselineEpisodeDetail() {
        launch(scenario: "populated")
        openEpisode(named: "First Coordinates")
        let primaryAction = app.buttons["episode.play"]
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 5))
        XCTAssertEqual(primaryAction.label, "Play Episode")

        let about = app.staticTexts["ABOUT THIS EPISODE"]
        scrollToHittable(about)

        let unavailable = app.descendants(matching: .any)["episode.noChapters"]
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        XCTAssertEqual(unavailable.label, "Chapters and transcript aren’t available for this episode.")

        let renderedNotes = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "episode.notes", "first dispatch")
        ).firstMatch
        XCTAssertTrue(renderedNotes.waitForExistence(timeout: 5))
        let collapsedHeight = renderedNotes.frame.height
        let showMore = app.buttons["Show more"]
        XCTAssertTrue(showMore.waitForExistence(timeout: 5))
        showMore.tap()
        XCTAssertTrue(app.buttons["Show less"].waitForExistence(timeout: 5))
        let expandedNotes = app.staticTexts["episode.notes"]
        XCTAssertGreaterThan(expandedNotes.frame.height, collapsedHeight)
        let fieldNotes = app.links["Atlas field notes"]
        scrollToHittable(fieldNotes)
        XCTAssertTrue(fieldNotes.isHittable)
        scrollToHittable(unavailable)

        let websiteRow = app.staticTexts["Episode Website"]
        scrollToHittable(websiteRow)
        XCTAssertTrue(websiteRow.isHittable)
        XCTAssertTrue(app.staticTexts["Open"].isHittable)

        launch(scenario: "populated")
        openEpisode(named: "Second Bearings")
        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.label.contains("Second Bearings"))
    }

    @MainActor
    func testLongEpisodeTitleUsesFullWidthHeader() {
        app.launchArguments.append("--podknot-player-long-title")
        launch(scenario: "populated")

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":atlas-001")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()

        let expectedTitle =
            "First Coordinates — an intentionally long fixture title that verifies the bottom player " +
            "remains usable when episode metadata exceeds the accessory's available width"
        let title = app.staticTexts["episode.detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, expectedTitle)
        XCTAssertGreaterThan(title.frame.height, 60)
        XCTAssertTrue(app.frame.contains(title.frame))

        let primaryAction = app.buttons["episode.play"]
        XCTAssertTrue(primaryAction.waitForExistence(timeout: 5))
        XCTAssertLessThan(title.frame.maxY, primaryAction.frame.minY)
    }

    @MainActor
    func testEpisodeDetailShowsChaptersAtCurrentPlaybackPosition() {
        launch(scenario: "playerChapters")
        openEpisode(named: "First Coordinates")

        let resume = app.buttons["episode.play"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertEqual(resume.label, "Resume Episode")

        let chapters = app.staticTexts["CHAPTERS"]
        scrollToHittable(chapters)
        for index in 0 ..< 6 {
            XCTAssertTrue(app.descendants(matching: .any)["episode.chapter.\(index)"].waitForExistence(timeout: 5))
        }

        let activeChapter = app.descendants(matching: .any)["episode.chapter.2"]
        scrollToHittable(activeChapter)
        XCTAssertTrue(activeChapter.label.contains("10:50"))
        XCTAssertTrue(activeChapter.label.contains("Forest signals"))
        XCTAssertTrue(activeChapter.label.contains("Playing"))
    }

    @MainActor
    private func openEpisode(named title: String) {
        let guid: String
        switch title {
        case "First Coordinates":
            guid = "atlas-001"
        case "Second Bearings":
            guid = "atlas-002"
        default:
            XCTFail("Unknown fixture episode \(title)")
            return
        }

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier ENDSWITH %@", ":\(guid)")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.navigationBars["Episode Info"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func scrollToHittable(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))

        let detail = app.scrollViews.firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        for _ in 0 ..< 5 where !element.isHittable {
            detail.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
    }

}
