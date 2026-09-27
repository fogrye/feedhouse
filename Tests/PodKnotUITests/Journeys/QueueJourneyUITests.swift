import XCTest

// The five end-to-end transitions share private navigation helpers in this suite.
// swiftlint:disable:next type_body_length
final class QueueJourneyUITests: PodKnotUITestCase, @unchecked Sendable {
    private let second = "atlas-002"
    private let third = "atlas-003"

    @MainActor
    func testHomeEnqueueRemoveRelaunchKeepsSurvivor() {
        launchHomeJourney()
        step("Remove seeded B from Up Next") {
            assertQueue([second, third], on: .upNext)
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Home release opens B detail and adds B after C") {
            openHomeRelease()
            performDetailAction("episode.addToUpNext", queued: false)
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            capture("Queued C then B")
        }
        step("Remove B again from Up Next") {
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            capture("Removed B leaving C")
        }
        step("Relaunch and verify survivor and detail action") {
            relaunchPreservingState()
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            capture("Restored C without B")
            openHomeRelease()
            assertDetailMenu(queued: false)
        }
    }

    @MainActor
    func testHomeEnqueueRelaunchThenRemoveRelaunchPersistsBothChanges() {
        launchHomeJourney()
        step("Remove seeded B and add B via Home detail") {
            assertQueue([second, third], on: .upNext)
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
            openHomeRelease()
            performDetailAction("episode.addToUpNext", queued: false)
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Relaunch retains newly appended B") {
            relaunchPreservingState()
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Remove B and relaunch retains removal") {
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            relaunchPreservingState()
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
    }

    @MainActor
    func testRepeatedQueueEntryPointsDoNotDuplicateEpisodes() {
        launchHomeJourney()
        step("Remove seeded B and add it via detail") {
            assertQueue([second, third], on: .upNext)
            removeBySwipe(second)
            assertQueue([third], on: .upNext)
            openHomeRelease()
            performDetailAction("episode.addToUpNext", queued: false)
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Home release context action cannot duplicate B") {
            let release = homeRelease()
            XCTAssertTrue(release.waitForExistence(timeout: 5))
            XCTAssertTrue(release.isHittable)
            release.press(forDuration: 1)
            let add = app.buttons["Add to Queue"]
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            XCTAssertTrue(add.isHittable)
            add.tap()
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Detail Play Next moves B without duplicating it") {
            openHomeRelease()
            performDetailAction("episode.playNext", queued: true)
            assertQueue([second, third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Detail remove and re-add track menu availability") {
            openHomeRelease()
            performDetailAction("episode.removeFromUpNext", queued: true)
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            openHomeRelease()
            performDetailAction("episode.addToUpNext", queued: false)
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Relaunch retains exactly one B") {
            relaunchPreservingState()
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            openHomeRelease()
            assertDetailMenu(queued: true)
        }
    }

    @MainActor
    func testReorderCancelClearAndConfirmClearAcrossQueueSurfaces() {
        launchOrdinaryJourney()
        step("Move C above B from Up Next") {
            assertQueue([second, third], on: .upNext)
            let reorder = app.buttons["queue.reorder"]
            XCTAssertTrue(reorder.waitForExistence(timeout: 5))
            reorder.tap()
            let source = app.buttons["Reorder Third Horizon"]
            let destination = app.buttons["Reorder Second Bearings"]
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertTrue(destination.waitForExistence(timeout: 5))
            XCTAssertTrue(source.isHittable)
            let aboveFirst = destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.5))
            let handle = source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            handle.press(forDuration: 0.6, thenDragTo: aboveFirst)
            let done = app.buttons["queue.edit.done"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            done.tap()
            assertQueue([third, second], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Inline queue cancel leaves reordered episodes") {
            assertQueue([third, second], on: .expandedPlayer)
            requestInlineClear()
            let dialog = app.sheets.matching(NSPredicate(format: "label == %@", "Clear Up Next?")).firstMatch
            XCTAssertTrue(dialog.waitForExistence(timeout: 5))
            app.navigationBars.firstMatch.tap()
            XCTAssertTrue(dialog.waitForNonExistence(timeout: 5))
            assertQueue([third, second], on: .expandedPlayer)
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Inline queue confirmed clear preserves current") {
            assertQueue([third, second], on: .expandedPlayer)
            requestInlineClear()
            let confirm = app.buttons["queue.clear.confirm"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertTrue(confirm.isHittable)
            confirm.tap()
            assertQueue([], on: .expandedPlayer)
            minimizePlayer()
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            assertQueue([], on: .upNext)
        }
        step("Relaunch retains empty Up Next and paused A") {
            relaunchPreservingState()
            assertQueue([], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
    }

    @MainActor
    func testMarkPlayedThenUnplayedDoesNotResurrectQueueItem() {
        launchOrdinaryJourney()
        step("Mark B played from Up Next") {
            assertQueue([second, third], on: .upNext)
            let row = queueRow(second)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.isHittable)
            row.swipeRight()
            let played = app.buttons["queue.markPlayed"]
            XCTAssertTrue(played.waitForExistence(timeout: 5))
            XCTAssertTrue(played.isHittable)
            played.tap()
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Library detail unplays B without requeueing") {
            openLibrarySecond()
            performDetailAction("episode.markUnplayed", queued: false)
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
        }
        step("Relaunch keeps B unplayed and outside queue") {
            relaunchPreservingState()
            assertQueue([third], on: .upNext)
            assertCurrentEpisode(title: "First Coordinates", paused: true)
            openLibrarySecond()
            let more = app.buttons["episode.more"]
            XCTAssertTrue(more.waitForExistence(timeout: 5))
            XCTAssertTrue(more.isHittable)
            more.tap()
            XCTAssertTrue(app.buttons["episode.markPlayed"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["episode.markUnplayed"].exists)
        }
    }

    @MainActor
    private func launchHomeJourney() {
        app.launchArguments = [
            "--podknot-gpodder-connected", "--podknot-library-date-order", "--podknot-home-releases"
        ]
        launch(scenario: "populated")
    }

    @MainActor
    private func launchOrdinaryJourney() {
        app.launchArguments = ["--podknot-gpodder-connected"]
        launch(scenario: "populated")
    }

    @MainActor
    private func homeRelease() -> XCUIElement {
        let home = tab("Home")
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        XCTAssertTrue(home.isHittable)
        home.tap()
        return app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "home.new.", ":atlas-002")
        ).firstMatch
    }

    @MainActor
    private func openHomeRelease() {
        let release = homeRelease()
        XCTAssertTrue(release.waitForExistence(timeout: 5))
        XCTAssertTrue(release.isHittable)
        release.tap()
        assertSecondDetail()
    }

    @MainActor
    private func openLibrarySecond() {
        let library = tab("Library")
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(library.isHittable)
        library.tap()
        let podcast = app.descendants(matching: .any)["Atlas Signals, PodKnot"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        XCTAssertTrue(podcast.isHittable)
        podcast.tap()
        let episode = app.buttons["Second Bearings"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        XCTAssertTrue(episode.isHittable)
        episode.tap()
        assertSecondDetail()
    }

    @MainActor
    private func assertSecondDetail() {
        let title = app.staticTexts["episode.detail.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Second Bearings")
    }

    @MainActor
    private func assertDetailMenu(queued: Bool) {
        assertSecondDetail()
        let more = app.buttons["episode.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        XCTAssertTrue(more.isHittable)
        more.tap()
        let expected = app.buttons[queued ? "episode.removeFromUpNext" : "episode.addToUpNext"]
        XCTAssertTrue(expected.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons[queued ? "episode.addToUpNext" : "episode.removeFromUpNext"].exists)
    }

    @MainActor
    private func performDetailAction(_ identifier: String, queued: Bool) {
        assertDetailMenu(queued: queued)
        let action = app.buttons[identifier]
        XCTAssertTrue(action.waitForExistence(timeout: 5), "Missing expected detail action \(identifier)")
        XCTAssertTrue(action.isHittable)
        action.tap()
    }

    @MainActor
    private func queueRow(_ guid: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "queue.row.", ":\(guid)"
        )).firstMatch
    }

    @MainActor
    private func removeBySwipe(_ guid: String) {
        let row = queueRow(guid)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable)
        row.swipeLeft()
        let remove = app.buttons["queue.remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }

    @MainActor
    private func requestInlineClear() {
        let clear = app.buttons["player.queue.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        XCTAssertTrue(app.buttons["queue.clear.confirm"].waitForExistence(timeout: 5))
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
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
