import XCTest

/// Playback controls the listener reaches on screen. What a relaunch restores, and what removing the episode left
/// for another does to the queue, are PlaybackRestartScenarioTests, PlaybackControllerTests and RestorationUITests.
final class PlaybackJourneyUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testPlayNowFromUpNextPutsTheEpisodeItLeftBackOnTopInEveryQueueSurface() {
        app.launchArguments = ["--feedhouse-gpodder-connected"]
        step("Launch with A playing and B, C queued") {
            launch(scenario: "populated")
            assertQueue(["atlas-002", "atlas-003"], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }

        step("Select B from Up Next: A was picked from outside Up Next, so it leaves") {
            // Only the row's Next control plays; the rest of the row opens episode details.
            let second = app.buttons["Play Second Bearings now"]
            XCTAssertTrue(second.waitForExistence(timeout: 5))
            XCTAssertTrue(second.isHittable)
            second.tap()
            assertQueue(["atlas-003"], on: .upNext)
            assertSelectedEpisode(title: "Second Bearings")
        }

        step("Select C from Up Next: B came from Up Next, so it goes back on top") {
            let third = app.buttons["Play Third Horizon now"]
            XCTAssertTrue(third.waitForExistence(timeout: 5))
            XCTAssertTrue(third.isHittable)
            third.tap()
            assertQueue(["atlas-002"], on: .upNext)
            assertSelectedEpisode(title: "Third Horizon")
        }

        step("Inspect the same queue in the expanded player") {
            assertQueue(["atlas-002"], on: .expandedPlayer)
            XCTAssertTrue(app.staticTexts["Third Horizon"].waitForExistence(timeout: 5))
        }

        step("Minimize with C still current") {
            minimizePlayer()
            assertSelectedEpisode(title: "Third Horizon")
        }
    }

    @MainActor
    func testBackgroundReturnKeepsPlayingAtTheSamePosition() {
        app.launchArguments = ["--feedhouse-gpodder-connected"]
        step("Launch A paused at 12:48 with an empty queue") {
            launch(scenario: "playerPaused")
            assertQueue([], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
        }

        step("Play A from the mini-player and keep the expanded-player position") {
            tapMiniTransport(expectedLabel: "Play")
            assertCurrentEpisode(title: "First Coordinates", paused: false)
            let progress = openProgress()
            XCTAssertEqual(progress.value as? String, "12:48 of 32:59")
        }

        step("Return from device Home with playback still running at the same position") {
            minimizePlayer()
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
            assertCurrentEpisode(title: "First Coordinates", paused: false)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: false)
        }

        step("Pause A from the mini-player") {
            tapMiniTransport(expectedLabel: "Pause")
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
        }
    }

    @MainActor
    private func assertSelectedEpisode(title: String) {
        let mini = app.buttons["player.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        let expected = NSPredicate(format: "label == %@", "\(title), Atlas Signals")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expected, object: mini)], timeout: 5),
            .completed
        )
    }

    @MainActor
    private func tapMiniTransport(expectedLabel: String) {
        let transport = app.buttons["player.mini.playPause"]
        XCTAssertTrue(transport.waitForExistence(timeout: 5))
        XCTAssertTrue(transport.isHittable)
        XCTAssertEqual(transport.label, expectedLabel)
        transport.tap()
    }

    @MainActor
    private func openProgress() -> XCUIElement {
        let player = openPlayer()
        let progress = app.sliders["player.progress"]
        reveal(progress, in: player)
        return progress
    }

    @MainActor
    private func assertProgress(_ expected: String) {
        let progress = openProgress()
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", expected), object: progress
            )], timeout: 5),
            .completed,
            "Expected position \(expected), got \(String(describing: progress.value))"
        )
    }
}
