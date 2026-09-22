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

    @MainActor
    func testHomeEpisodeSwipeActionsMarkPlayedAndAddToQueue() {
        launch(scenario: "alreadyFollowing")
        tab("Home").tap()

        let newEpisodes = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.new."))
        XCTAssertTrue(newEpisodes.firstMatch.waitForExistence(timeout: 5))
        let playedEpisode = app.buttons[newEpisodes.firstMatch.identifier]
        playedEpisode.swipeRight()

        let markPlayed = app.buttons["episode.markPlayed"]
        XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
        markPlayed.tap()
        XCTAssertTrue(playedEpisode.waitForNonExistence(timeout: 5))

        let queuedEpisode = newEpisodes.firstMatch
        XCTAssertTrue(queuedEpisode.waitForExistence(timeout: 5))
        let queuedEpisodeTitle = queuedEpisode.label
        queuedEpisode.swipeLeft()

        let addToQueue = app.buttons["episode.addToQueue"]
        XCTAssertTrue(addToQueue.waitForExistence(timeout: 5))
        addToQueue.tap()

        tab("Up Next").tap()
        let queue = app.descendants(matching: .any)["queue.list"]
        XCTAssertTrue(queue.waitForExistence(timeout: 5))
        XCTAssertTrue(
            queue.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", queuedEpisodeTitle))
                .firstMatch
                .waitForExistence(timeout: 5)
        )
    }
}
