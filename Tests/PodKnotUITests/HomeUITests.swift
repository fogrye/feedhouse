import XCTest

final class HomeUITests: PodKnotUITestCase {
    @MainActor
    func testContinueListeningAndNewEpisodesReflectSnapshot() {
        launch(scenario: "populated")
        tab("Home").tap()

        XCTAssertTrue(app.staticTexts["Continue Listening"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New Episodes"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "home.continue.")
            ).firstMatch.exists
        )
        XCTAssertTrue(
            app.buttons.matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "home.new.")
            ).firstMatch.exists
        )
    }

    @MainActor
    func testHomeEpisodeTapOpensDetailWithoutChangingCurrentUntilPlay() {
        launch(scenario: "populated")
        tab("Home").tap()

        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        let currentLabel = miniPlayer.label

        let newEpisode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.new.")).firstMatch
        XCTAssertTrue(newEpisode.waitForExistence(timeout: 5))
        newEpisode.tap()

        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.label, currentLabel)

        play.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertNotEqual(miniPlayer.label, currentLabel)
    }
}
