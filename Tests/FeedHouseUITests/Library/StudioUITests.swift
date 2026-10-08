import XCTest

final class StudioUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testStudioGridOpensFromPodcastMenuAndPreviewsAnotherShow() {
        app.launchArguments.append("--feedhouse-studio-matches")
        launch(scenario: "populated")
        openLibraryPodcast()
        XCTAssertTrue(app.buttons["podcast.studio"].waitForExistence(timeout: 10))

        app.buttons["podcast.more"].tap()
        let studioAction = app.buttons["podcast.viewStudio"]
        XCTAssertTrue(studioAction.waitForExistence(timeout: 5))
        studioAction.tap()
        XCTAssertTrue(app.staticTexts["studio.title"].wait(for: \.label, toEqual: "FeedHouse", timeout: 5))
        XCTAssertEqual(app.staticTexts["studio.count"].label, "4 podcasts")
        XCTAssertEqual(app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "studio.podcast."
        )).count, 4)
        XCTAssertTrue(app.buttons["studio.podcast.https://fixtures.feedhouse.example/atlas.xml"].exists)
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
        let tomorrow = app.buttons["studio.podcast.https://fixtures.feedhouse.example/tomorrow.xml"]
        let night = app.buttons["studio.podcast.https://fixtures.feedhouse.example/night.xml"]
        let route = app.buttons["studio.podcast.https://fixtures.feedhouse.example/route.xml"]
        let atlas = app.buttons["studio.podcast.https://fixtures.feedhouse.example/atlas.xml"]
        XCTAssertLessThan(tomorrow.frame.minX, night.frame.minX)
        XCTAssertEqual(tomorrow.frame.minY, night.frame.minY, accuracy: 1)
        XCTAssertLessThan(tomorrow.frame.minY, route.frame.minY)
        XCTAssertLessThan(route.frame.minX, atlas.frame.minX)
        XCTAssertEqual(route.frame.minY, atlas.frame.minY, accuracy: 1)
        attachScreenshot(named: "Four-podcast studio grid")

        night.tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Night Shift"].exists)
        app.buttons["podcast.follow"].tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["podcast.detail.title"].label, "Night Shift")
    }

    @MainActor
    func testStudioLinkAndMenuActionAreAbsentWithOneMatch() {
        launch(scenario: "populated")
        openLibraryPodcast()
        // The fixture directory answers at once, so by the time the menu is open the lookup has settled.
        let more = app.buttons["podcast.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.buttons["podcast.playLatest"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["podcast.viewStudio"].exists)
        XCTAssertFalse(app.buttons["podcast.studio"].exists)
        XCTAssertTrue(app.staticTexts["FeedHouse"].exists)
    }

    @MainActor
    func testStudioOpensFromLibraryAndEpisodeMenus() {
        app.launchArguments.append("--feedhouse-studio-matches")
        launch(scenario: "populated")
        tab("Library").tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, FeedHouse"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.press(forDuration: 1)
        let studioAction = app.buttons["library.podcast.viewStudio"]
        XCTAssertTrue(studioAction.waitForExistence(timeout: 10))
        studioAction.tap()
        XCTAssertTrue(app.staticTexts["studio.count"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["studio.count"].label, "4 podcasts")

        openLibraryEpisode(named: "First Coordinates")
        XCTAssertTrue(app.buttons["episode.studio"].waitForExistence(timeout: 10))
        app.buttons["episode.more"].tap()
        let episodeStudioAction = app.buttons["episode.viewStudio"]
        XCTAssertTrue(episodeStudioAction.waitForExistence(timeout: 5))
        episodeStudioAction.tap()
        XCTAssertTrue(app.staticTexts["studio.count"].wait(for: \.label, toEqual: "4 podcasts", timeout: 5))
    }

    @MainActor
    func testStudioNameReplacesHeaderInToolbarAfterScrolling() {
        app.launchArguments += ["--feedhouse-studio-matches", "--feedhouse-studio-many"]
        launch(scenario: "populated")
        openLibraryPodcast()
        let author = app.buttons["podcast.studio"]
        XCTAssertTrue(author.waitForExistence(timeout: 10))
        author.tap()
        XCTAssertTrue(app.staticTexts["studio.count"].wait(for: \.label, toEqual: "8 podcasts", timeout: 5))
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
        let grid = app.scrollViews.firstMatch
        for _ in 0 ..< 4 where !app.staticTexts["studio.collapsedTitle"].exists {
            grid.swipeUp()
        }
        XCTAssertEqual(app.staticTexts["studio.collapsedTitle"].label, "FeedHouse")
        for _ in 0 ..< 4 where app.staticTexts["studio.collapsedTitle"].exists {
            grid.swipeDown()
        }
        XCTAssertFalse(app.staticTexts["studio.collapsedTitle"].exists)
    }
}
