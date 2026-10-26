import XCTest

/// Play On between the paired iPhone and Watch simulators over real WatchConnectivity, on their real libraries.
/// Opt-in: start FeedHouse on the paired iPhone simulator first, then run with
/// `TEST_RUNNER_FEEDHOUSE_PAIRED_WATCH=1 xcodebuild test … -only-testing:FeedHouseWatchUITests/WatchPairedPlayOnUITests`.
/// It resumes the iPhone's current episode, or plays the first New Releases episode when there is none; either
/// must stream on both simulators and have a few minutes left. Run it also with FeedHouse in the background on
/// the iPhone (`xcrun simctl launch <iPhone> com.apple.Preferences`), where the iPhone's UI clock stops.
final class WatchPairedPlayOnUITests: WatchUITestCase, @unchecked Sendable {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FEEDHOUSE_PAIRED_WATCH"] == "1",
                          "Needs FeedHouse running on the paired iPhone simulator; see the class comment")
    }

    @MainActor
    func testPlaybackMovesBothWaysWithoutLosingItsPlace() {
        app.launch()
        if app.buttons["watch.nowPlaying"].waitForExistence(timeout: 10) {
            tap("watch.nowPlaying")
            XCTAssertTrue(app.buttons["watch.player.toggle"].waitForExistence(timeout: 10))
            if app.buttons["watch.player.toggle"].value as? String == "Paused" { tap("watch.player.toggle") }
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
        let onPhone = elapsed()

        tap("watch.player.options")
        tap("watch.options.route.watch")
        wait(selected: "watch.options.route.watch")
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

    @MainActor
    private func wait(selected id: String, file: StaticString = #filePath, line: UInt = #line) {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"),
                                                 object: app.buttons.matching(identifier: id).firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, "\(id) never selected",
                       file: file, line: line)
    }
}
