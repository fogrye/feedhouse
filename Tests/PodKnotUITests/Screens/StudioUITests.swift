import XCTest

final class StudioUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testStudioGridOpensFromPodcastMenuAndPreviewsAnotherShow() {
        app.launchArguments.append("--podknot-studio-matches")
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        XCTAssertTrue(app.buttons["podcast.studio"].waitForExistence(timeout: 10))

        app.buttons["podcast.more"].tap()
        let studioAction = app.buttons["podcast.viewStudio"]
        XCTAssertTrue(studioAction.waitForExistence(timeout: 5))
        studioAction.tap()
        XCTAssertEqual(app.staticTexts["studio.title"].label, "PodKnot")
        XCTAssertEqual(app.staticTexts["studio.count"].label, "4 podcasts")
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "studio.podcast."
        )).count, 4)
        XCTAssertTrue(app.buttons["studio.podcast.https://fixtures.podknot.example/atlas.xml"].exists)
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
        let tomorrow = app.buttons["studio.podcast.https://fixtures.podknot.example/tomorrow.xml"]
        let night = app.buttons["studio.podcast.https://fixtures.podknot.example/night.xml"]
        let route = app.buttons["studio.podcast.https://fixtures.podknot.example/route.xml"]
        let atlas = app.buttons["studio.podcast.https://fixtures.podknot.example/atlas.xml"]
        XCTAssertLessThan(tomorrow.frame.minX, night.frame.minX)
        XCTAssertEqual(tomorrow.frame.minY, night.frame.minY, accuracy: 1)
        XCTAssertLessThan(tomorrow.frame.minY, route.frame.minY)
        XCTAssertLessThan(route.frame.minX, atlas.frame.minX)
        XCTAssertEqual(route.frame.minY, atlas.frame.minY, accuracy: 1)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Four-podcast studio grid"
        capture.lifetime = .keepAlways
        add(capture)

        app.buttons["studio.podcast.https://fixtures.podknot.example/night.xml"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Night Shift"].exists)
        app.buttons["podcast.follow"].tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["podcast.detail.title"].label, "Night Shift")
    }

    @MainActor
    func testStudioLinkAndMenuActionAreAbsentWithOneMatch() {
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
        XCTAssertTrue(app.staticTexts["PodKnot"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["podcast.studio"].waitForExistence(timeout: 2))
        app.buttons["podcast.more"].tap()
        XCTAssertFalse(app.buttons["podcast.viewStudio"].exists)
    }

    @MainActor
    func testStudioOpensFromLibraryAndEpisodeMenus() {
        app.launchArguments.append("--podknot-studio-matches")
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.press(forDuration: 1)
        let studioAction = app.buttons["library.podcast.viewStudio"]
        XCTAssertTrue(studioAction.waitForExistence(timeout: 10))
        studioAction.tap()
        XCTAssertTrue(app.staticTexts["studio.count"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["studio.count"].label, "4 podcasts")

        tab("Home").tap()
        let episode = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
        ).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.buttons["episode.studio"].waitForExistence(timeout: 10))
        app.buttons["episode.more"].tap()
        let episodeStudioAction = app.buttons["episode.viewStudio"]
        XCTAssertTrue(episodeStudioAction.waitForExistence(timeout: 5))
        episodeStudioAction.tap()
        XCTAssertEqual(app.staticTexts["studio.count"].label, "4 podcasts")
    }

    @MainActor
    func testStudioNameReplacesHeaderInToolbarAfterScrolling() {
        app.launchArguments += ["--podknot-studio-matches", "--podknot-studio-many"]
        launch(scenario: "populated")
        tab("Library").tap()
        app.descendants(matching: .any)["Atlas Signals, PodKnot"].tap()
        let author = app.buttons["podcast.studio"]
        XCTAssertTrue(author.waitForExistence(timeout: 10))
        author.tap()
        XCTAssertEqual(app.staticTexts["studio.count"].label, "8 podcasts")
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
        let grid = app.scrollViews.firstMatch
        for _ in 0 ..< 4 where !app.staticTexts["studio.collapsedTitle"].exists {
            grid.swipeUp()
        }
        XCTAssertEqual(app.staticTexts["studio.collapsedTitle"].label, "PodKnot")
        for _ in 0 ..< 4 where app.staticTexts["studio.collapsedTitle"].exists {
            grid.swipeDown()
        }
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
    }
}
