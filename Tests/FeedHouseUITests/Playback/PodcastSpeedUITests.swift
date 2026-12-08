import XCTest

final class PodcastSpeedUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testThreeEpisodesAtTheSameSpeedBecomeThePodcastSpeed() {
        launch(scenario: "populated")
        for (index, title) in ["First Coordinates", "Second Bearings", "Third Horizon"].enumerated() {
            if index == 0 {
                openLibraryEpisode(named: title)
            } else {
                // Back to the podcast page, whose rows are already on screen.
                let back = app.buttons["BackButton"]
                XCTAssertTrue(back.waitForExistence(timeout: 5))
                back.tap()
                let row = app.buttons[title]
                XCTAssertTrue(row.waitForExistence(timeout: 5))
                // Rows under the floating dock would tap the mini player instead.
                for _ in 0 ..< 4 where !(row.isHittable && row.frame.midY < 690) {
                    app.swipeUp()
                }
                XCTAssertTrue(row.isHittable && row.frame.midY < 690)
                row.tap()
                XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
            }
            let play = app.buttons["episode.play"]
            XCTAssertTrue(play.waitForExistence(timeout: 5))
            play.tap()
            XCTAssertTrue(app.buttons["player.mini"].wait(for: \.label, toEqual: "\(title), Atlas Signals", timeout: 5))
            let player = openPlayer()
            let speed = app.buttons["player.speed"]
            reveal(speed, in: player)
            XCTAssertEqual(speed.value as? String, "1×")
            speed.tap()
            let option = app.menuItems["1.5×"]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertEqual(speed.value as? String, "1.5×")
            minimizePlayer()
        }

        let toast = app.descendants(matching: .any)["podcastSpeed.toast"]
        XCTAssertTrue(toast.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Atlas Signals will now start at 1.5×"].exists)
        attachScreenshot(named: "Podcast speed learned")

        tab("Settings").tap()
        let link = app.descendants(matching: .any)["settings.podcastSpeeds.link"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let row = app.descendants(matching: .any)["settings.podcastSpeed.Atlas Signals"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("1.5×"))

        openLibraryEpisode(named: "First Coordinates")
        let play = app.buttons["episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(app.buttons["player.mini"].wait(for: \.label, toEqual: "First Coordinates, Atlas Signals", timeout: 5))
        let player = openPlayer()
        let speed = app.buttons["player.speed"]
        reveal(speed, in: player)
        XCTAssertEqual(speed.value as? String, "1.5×")
        minimizePlayer()

        openLibraryPodcast()
        let following = app.buttons["podcast.detail.following"]
        XCTAssertTrue(following.waitForExistence(timeout: 5))
        following.tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.playbackSpeed"].waitForExistence(timeout: 5))
    }
}
