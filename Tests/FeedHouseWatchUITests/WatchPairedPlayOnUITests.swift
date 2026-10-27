import XCTest

/// Play On and the shared session between the paired iPhone and Watch simulators over real WatchConnectivity, on
/// their real libraries. Opt-in: start FeedHouse on the paired iPhone simulator first, then run with
/// `TEST_RUNNER_FEEDHOUSE_PAIRED_WATCH=1 xcodebuild test … -only-testing:FeedHouseWatchUITests/WatchPairedPlayOnUITests`.
/// It resumes the iPhone's current episode, or plays the first New Releases episode when there is none; either
/// must stream on both simulators and have a few minutes left. Run it also with FeedHouse in the background on
/// the iPhone (`xcrun simctl launch <iPhone> com.apple.Preferences`), where the iPhone's UI clock stops. Give the
/// iPhone an Up Next for the session check to compare more than two empty lists.
final class WatchPairedPlayOnUITests: WatchUITestCase, @unchecked Sendable {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FEEDHOUSE_PAIRED_WATCH"] == "1",
                          "Needs FeedHouse running on the paired iPhone simulator; see the class comment")
    }

    @MainActor
    func testPlaybackMovesBothWaysWithoutLosingItsPlace() {
        startOnPhone()
        let onPhone = elapsed()
        tap("watch.player.options")
        let phoneUpNext = app.buttons["watch.options.upNext"].label

        tap("watch.options.route.watch")
        wait(selected: "watch.options.route.watch")
        // The Watch continues the iPhone's session, Up Next included.
        XCTAssertEqual(app.buttons["watch.options.upNext"].label, phoneUpNext)
        tap("watch.back")
        assertPlaying(true)
        let movedToWatch = elapsed()
        XCTAssertGreaterThanOrEqual(movedToWatch, onPhone - 1, "The Watch started behind the iPhone")
        sleep(5)
        let onWatch = elapsed()
        XCTAssertGreaterThan(onWatch, movedToWatch, "The Watch isn't playing")

        tap("watch.player.options")
        tap("watch.options.route.phone")
        wait(selected: "watch.options.route.phone")
        tap("watch.back")
        assertPlaying(true)
        let movedToPhone = elapsed()
        XCTAssertGreaterThanOrEqual(movedToPhone, onWatch - 1, "The iPhone started behind the Watch")

        // The Watch's last position must not pull the paused iPhone back to it.
        sleep(3)
        tap("watch.player.toggle")
        assertPlaying(false)
        let paused = elapsed()
        sleep(2)
        tap("watch.player.toggle")
        assertPlaying(true)
        sleep(2)
        XCTAssertGreaterThanOrEqual(elapsed(), paused, "Resuming on the iPhone jumped back")
        tap("watch.player.toggle")
        assertPlaying(false)
    }

    /// The iPhone follows the session the Watch used last: an episode chosen and paused on the Watch is what the
    /// iPhone holds when playback returns to it, at the Watch's position, without a takeover.
    @MainActor
    func testIPhoneTakesTheSessionTheWatchUsedLast() {
        startOnPhone()
        let first = app.buttons["watch.player.title"].label
        tap("watch.player.options")
        tap("watch.options.route.watch")
        wait(selected: "watch.options.route.watch")
        tap("watch.back")
        tap("watch.player.toggle")
        assertPlaying(false)
        for _ in 0..<4 where app.buttons["watch.back"].exists { tap("watch.back") }

        // Any other episode on Home; earlier runs leave most of them started.
        let row = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'watch.episode.' AND NOT (label CONTAINS %@)", first
        )).firstMatch
        scrollTo(row)
        row.tap()
        tap("watch.episode.play")
        assertPlaying(true)
        let chosen = app.buttons["watch.player.title"].label
        XCTAssertNotEqual(chosen, first)
        waitForElapsed(atLeast: 4)
        tap("watch.player.toggle")
        assertPlaying(false)
        let paused = elapsed()
        // The Watch sends its session a moment after the pause; the iPhone adopts it.
        sleep(2)

        tap("watch.player.options")
        tap("watch.options.route.phone")
        wait(selected: "watch.options.route.phone")
        tap("watch.back")
        assertLabel("watch.player.title", chosen)
        assertPlaying(false)
        XCTAssertEqual(elapsed(), paused, accuracy: 2, "The iPhone isn't where the Watch paused")
    }

    /// Resumes the iPhone's current episode, or plays the first unstarted New Releases episode there.
    @MainActor
    private func startOnPhone() {
        app.launch()
        // The player opens on its own when something already plays.
        let toggle = app.buttons["watch.player.toggle"], nowPlaying = app.buttons["watch.nowPlaying"]
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in toggle.exists || nowPlaying.exists },
                                              object: nil)
        if XCTWaiter.wait(for: [shown], timeout: 10) == .completed {
            if !toggle.exists { tap("watch.nowPlaying") }
            XCTAssertTrue(toggle.waitForExistence(timeout: 10))
            if toggle.value as? String == "Paused" { tap("watch.player.toggle") }
        } else {
            // New Releases rows read "· N min"; started episodes read "· N min left" and may be near their end.
            let row = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'watch.episode.' AND NOT (label CONTAINS ' left')"
            )).firstMatch
            scrollTo(row)
            row.tap()
            if app.buttons["watch.episode.play"].waitForExistence(timeout: 3) { tap("watch.episode.play") }
        }
        assertPlaying(true)
        waitForElapsed(atLeast: 1)
    }

    @MainActor
    private func wait(selected id: String, file: StaticString = #filePath, line: UInt = #line) {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"),
                                                 object: app.buttons.matching(identifier: id).firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, "\(id) never selected",
                       file: file, line: line)
    }
}
