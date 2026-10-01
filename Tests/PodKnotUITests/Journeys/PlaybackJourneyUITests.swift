import XCTest

final class PlaybackJourneyUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testSelectingQueuedEpisodeRemovingInterruptedEpisodeAndRelaunch() {
        app.launchArguments = ["--podknot-gpodder-connected"]
        step("Launch with A playing and B, C queued") {
            launch(scenario: "populated")
            assertQueue(["atlas-002", "atlas-003"], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }

        step("Select C from Up Next and keep interrupted A ahead of B") {
            // Only the row's Next control plays; the rest of the row opens episode details.
            let third = app.buttons["Play Third Horizon now"]
            XCTAssertTrue(third.waitForExistence(timeout: 5))
            XCTAssertTrue(third.isHittable)
            third.tap()
            assertQueue(["atlas-001", "atlas-002"], on: .upNext)
            assertSelectedEpisode(title: "Third Horizon")
        }

        step("Inspect the same interrupted queue in the expanded player") {
            assertQueue(["atlas-001", "atlas-002"], on: .expandedPlayer)
            XCTAssertTrue(app.staticTexts["Third Horizon"].waitForExistence(timeout: 5))
        }

        step("Remove interrupted A without removing current C") {
            let interrupted = queueRow("atlas-001", on: .expandedPlayer)
            XCTAssertTrue(interrupted.waitForExistence(timeout: 5))
            XCTAssertTrue(interrupted.isHittable)
            interrupted.swipeLeft()
            let remove = app.buttons["queue.remove"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            XCTAssertTrue(remove.isHittable)
            remove.tap()
            assertQueue(["atlas-002"], on: .expandedPlayer)
            XCTAssertTrue(app.staticTexts["Third Horizon"].waitForExistence(timeout: 5))
        }

        step("Navigate Home, Library, and Up Next without changing playback") {
            minimizePlayer()
            assertSelectedEpisode(title: "Third Horizon")
            for destination in ["Home", "Library", "Up Next"] {
                let destinationTab = tab(destination)
                XCTAssertTrue(destinationTab.waitForExistence(timeout: 5))
                XCTAssertTrue(destinationTab.isHittable)
                destinationTab.tap()
                XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
                assertSelectedEpisode(title: "Third Horizon")
            }
            assertQueue(["atlas-002"], on: .upNext)
        }

        step("Relaunch with C paused and only B queued") {
            relaunchPreservingState()
            assertQueue(["atlas-002"], on: .upNext)
            assertCurrentEpisode(title: "Third Horizon", paused: true)
        }
    }

    @MainActor
    func testBackgroundReturnAndRelaunchHaveDifferentPlaybackSemantics() {
        app.launchArguments = ["--podknot-gpodder-connected"]
        step("Launch A paused at 12:48 with an empty queue") {
            launch(scenario: "playerPaused")
            assertQueue([], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
        }

        step("Play A from the mini-player") {
            tapMiniTransport(expectedLabel: "Play")
            assertCurrentEpisode(title: "First Coordinates", paused: false)
            assertQueue([], on: .upNext)
        }
        step("Pause A from the mini-player") {
            tapMiniTransport(expectedLabel: "Pause")
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertQueue([], on: .upNext)
        }
        step("Resume A and record the expanded-player position") {
            tapMiniTransport(expectedLabel: "Play")
            assertCurrentEpisode(title: "First Coordinates", paused: false)
            assertQueue([], on: .upNext)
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
            assertQueue([], on: .upNext)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: false)
        }

        step("Pause A before process relaunch") {
            tapMiniTransport(expectedLabel: "Pause")
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertQueue([], on: .upNext)
            assertProgress("12:48 of 32:59")
            minimizePlayer()
        }
        step("Relaunch with A paused and the position unchanged") {
            relaunchPreservingState()
            assertQueue([], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertProgress("12:48 of 32:59")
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
    private func minimizePlayer() {
        let minimize = app.buttons["Minimize player"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertTrue(minimize.isHittable)
        minimize.tap()
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func openProgress() -> XCUIElement {
        let mini = app.buttons["player.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        XCTAssertTrue(mini.isHittable)
        mini.tap()
        XCTAssertTrue(app.descendants(matching: .any)["player.nowPlaying"].waitForExistence(timeout: 5))
        let progress = app.sliders["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        for _ in 0 ..< 3 where !progress.isHittable {
            app.descendants(matching: .any)["player.nowPlaying"].swipeUp()
        }
        XCTAssertTrue(progress.isHittable)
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
