import XCTest

/// Playback on the Watch itself: streaming, downloaded audio without the phone, player controls and
/// state that must survive a relaunch.
final class WatchLocalPlaybackUITests: WatchUITestCase, @unchecked Sendable {
    @MainActor
    func testDownloadAndOfflinePlaybackWithoutPhone() {
        launch()
        tap("watch.episode.river-trail")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.ready"].appears(within: 20))
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.forward")
        waitForElapsed(atLeast: 30)
        tap("watch.player.toggle")
        assertPlaying(false)
        let beforeSeek = elapsed()
        tap("watch.player.backward")
        waitForElapsed(below: beforeSeek - 10)
        let saved = elapsed()
        XCTAssertEqual(saved, beforeSeek - 15, accuracy: 2, "Skip back works while paused")

        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(false)
        waitForElapsed(near: saved, accuracy: 2, "Paused position after the backward seek is restored")
        tap("watch.player.toggle")
        assertPlaying(true)
        waitForElapsed(atLeast: saved + 2)
        screenshot("Independent offline playback")
    }

    @MainActor
    func testStreamsEpisodeWithoutDownloadWhenOnline() {
        launch()
        tap("watch.episode.river-trail")
        XCTAssertFalse(app.staticTexts["watch.download.ready"].exists)
        tap("watch.episode.play")
        assertPlaying(true)
        assertLabel("watch.player.title", "Following the river trail")
        waitForElapsed(atLeast: 2)
        screenshot("Streaming without a download")
    }

    @MainActor
    func testOfflineControlsPlayLocallyWithoutPhoneRoute() {
        launch(flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        assertPlaying(false)
        waitForElapsed(near: 30, accuracy: 1, "The offline session opens paused at its saved position")
        tap("watch.player.toggle")
        assertPlaying(true)
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.route.watch"].satisfies("isSelected == true", within: 5))
        XCTAssertFalse(app.descendants(matching: .any)["watch.options.route.phone"].exists)
        screenshot("Local playback without phone")
    }

    /// The whole button takes the tap, not only its glyph: a finger landing near the edge must still skip.
    @MainActor
    func testSkipButtonsTakeTapsNearTheirEdge() {
        launch(flags: ["--watch-offline"])
        tap("watch.nowPlaying")
        assertPlaying(false)
        waitForElapsed(near: 30, accuracy: 1, "The offline session opens paused at its saved position")
        let edge = CGVector(dx: 0.1, dy: 0.1)
        app.buttons["watch.player.forward"].coordinate(withNormalizedOffset: edge).tap()
        waitForElapsed(near: 60, accuracy: 1, "A tap near the forward button's edge skips 30 s")
        app.buttons["watch.player.backward"].coordinate(withNormalizedOffset: edge).tap()
        waitForElapsed(near: 45, accuracy: 1, "A tap near the back button's edge skips 15 s")
    }

    @MainActor
    func testDigitalCrownKeepsPlaybackActionsFixed() {
        launch()
        tap("watch.nowPlaying")
        tap("watch.player.toggle")
        assertPlaying(true)
        let toggle = app.buttons["watch.player.toggle"]
        let before = toggle.frame
        // The Crown sets the volume through a system-owned control that isn't in the accessibility tree, so no test
        // can see that a turn was received. The pauses give a received turn time to (wrongly) move the layout, and
        // the Crown-scrolls-Home and speed picker tests cover that the Crown reaches the screen it is meant for.
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.5)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        XCTAssertEqual(toggle.frame, before)
        XCTAssertTrue(poll(timeout: 2) { app.buttons["watch.player.backward"].isHittableNow })
        XCTAssertTrue(poll(timeout: 2) { app.buttons["watch.player.forward"].isHittableNow })
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        XCTAssertEqual(toggle.frame, before)
        screenshot("Fixed player with Crown volume")
        let title = app.buttons["watch.player.title"]
        XCTAssertGreaterThanOrEqual(title.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(title.frame.maxX, app.frame.maxX)
        title.tap()
        XCTAssertTrue(app.buttons["watch.episode.play"].appears(within: 10))
    }

    /// Library stays at the top of Home, above however many new episodes there are.
    @MainActor
    func testHomeKeepsLibraryAboveEpisodes() {
        launch()
        let episode = app.buttons["watch.episode.forest-remembers"]
        XCTAssertTrue(episode.appears(within: 10))
        XCTAssertLessThan(app.buttons["watch.library"].frame.minY, episode.frame.minY)
    }

    /// Returning to the app while it plays opens the player, wherever the listener left it.
    @MainActor
    func testReturningWhilePlayingOpensThePlayer() {
        launch()
        tap("watch.nowPlaying")
        tap("watch.player.toggle")
        assertPlaying(true)
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.library"].appears(within: 5))
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        assertPlaying(true)
        XCTAssertTrue(app.buttons["watch.player.title"].exists)
    }

    @MainActor
    func testPlayedAndUnplayedStatePersist() {
        launch()
        tap("watch.episode.forest-remembers")
        tap("watch.episode.played")
        assertLabel("watch.episode.played", "Mark Unplayed")

        launch(reset: false)
        tap("watch.library")
        tap("watch.podcast.Field Atlas")
        tap("watch.episode.forest-remembers")
        assertLabel("watch.episode.played", "Mark Unplayed")
        tap("watch.episode.played")
        assertLabel("watch.episode.played", "Mark Played")
    }

    @MainActor
    func testMissingAudioRouteExplainsAndRecoversThroughChooseDevice() {
        launch(flags: ["--watch-no-audio-route"])
        tap("watch.nowPlaying")
        tap("watch.player.toggle")
        XCTAssertTrue(app.staticTexts["Connect headphones"].appears(within: 10))
        screenshot("Headphones required")
        tap("watch.issue.chooseDevice")
        assertPlaying(true)
    }

    @MainActor
    func testPlaybackSpeedAppliesAndPersistsOnWatch() {
        launch()
        tap("watch.nowPlaying")
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains("1× · Normal"))
        tap("watch.options.speed")
        let picker = app.descendants(matching: .any)["watch.speed.picker"]
        XCTAssertTrue(picker.appears(within: 5))
        XCTAssertEqual(picker.value as? String, "1×")
        // Speed applies as the Crown turns; Back closes, there is no Done.
        let turned = rotateCrown(delta: 0.15) { picker.value as? String != "1×" }
        XCTAssertTrue(turned, "The Crown never changed the speed from \(picker.value as? String ?? "nothing")")
        let chosen = picker.value as? String ?? ""
        screenshot("Playback speed picker")
        sleep(1)
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.options.speed"].satisfies("label CONTAINS %@", chosen, within: 5), chosen)

        launch(reset: false)
        tap("watch.nowPlaying")
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.speed"].label.contains(chosen), chosen)
    }

    /// The player covers Home, and the options fade in over the player; Back peels one layer at a time.
    @MainActor
    func testOptionsLayerOverPlayerAndBackPeelsOneLayer() {
        launch()
        tap("watch.nowPlaying")
        let toggle = app.buttons["watch.player.toggle"]
        XCTAssertTrue(toggle.appears(within: 10))
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.speed"].appears(within: 5))
        XCTAssertTrue(poll(timeout: 5) { !toggle.isHittable }, "The options layer covers the player's controls")
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.options.speed"].disappears(within: 5))
        XCTAssertTrue(toggle.appears(within: 5))
        XCTAssertTrue(poll(timeout: 5) { toggle.isHittableNow }, "The player's controls come back under Back")
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.library"].appears(within: 5))
    }

    /// Closing the player hands the Crown back to Home: it scrolls Home again without touching the screen first.
    @MainActor
    func testCrownScrollsHomeAfterClosingPlayer() {
        launch()
        let library = app.buttons["watch.library"]
        func crownScrollsHome(_ message: String) {
            let top = library.frame.minY
            let turnedAway = rotateCrown(delta: 1) { library.frame.minY < top - 10 }
            XCTAssertTrue(turnedAway, message)
            let turnedBack = rotateCrown(delta: -1) { abs(library.frame.minY - top) <= 2 }
            XCTAssertTrue(turnedBack, message)
        }
        crownScrollsHome("The Crown scrolls Home before the player opens")
        tap("watch.nowPlaying")
        XCTAssertTrue(app.buttons["watch.player.toggle"].appears(within: 10))
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.player.toggle"].disappears(within: 5))
        crownScrollsHome("The Crown scrolls Home after the player closes")
    }
}

/// Download management: removal, failure and retry.
final class WatchDownloadsUITests: WatchUITestCase, @unchecked Sendable {
    @MainActor
    func testRemovingDownloadDisablesLocalPlaybackAndPersists() {
        launch()
        tap("watch.episode.forest-remembers")
        tap("watch.download.remove")
        let confirm = app.buttons["Remove Download"].firstMatch
        XCTAssertTrue(confirm.appears(within: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["watch.download.start"].appears(within: 10))
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled)

        launch(reset: false, flags: ["--watch-offline"])
        tap("watch.episode.forest-remembers")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.error"].appears(within: 15))
        tap("watch.episode.play")
        XCTAssertTrue(app.staticTexts["Not on this Watch"].appears(within: 10))
        screenshot("Offline download recovery")
        tap("watch.issue.showDownloads")
        // On Watch keeps the failed attempt visible so it can be retried.
        XCTAssertTrue(app.buttons["watch.episode.forest-remembers"].appears(within: 10))
        XCTAssertFalse(app.staticTexts["Not on this Watch"].exists)
    }

    @MainActor
    func testDownloadFailureCanRetryWithoutLosingLibrary() {
        launch(flags: ["--watch-download-failure"])
        tap("watch.episode.river-trail")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.error"].appears(within: 15))
        XCTAssertTrue(app.buttons["watch.episode.play"].isEnabled)

        launch(reset: false)
        tap("watch.episode.river-trail")
        tap("watch.download.start")
        XCTAssertTrue(app.staticTexts["watch.download.ready"].appears(within: 20))
    }
}

/// A reachable iPhone owns playback; the Watch only sends commands.
final class WatchPhoneRouteUITests: WatchUITestCase, @unchecked Sendable {
    @MainActor
    func testReachablePhoneTakesPlaybackWithoutWatchDownload() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.episode.river-trail")
        XCTAssertFalse(app.staticTexts["watch.download.ready"].exists)
        tap("watch.episode.play")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
        // The iPhone's clock runs while playing, so skips are measured paused.
        tap("watch.player.toggle")
        assertPlaying(false)
        let initial = pausedElapsed()
        tap("watch.player.forward")
        waitForElapsed(near: initial + 30, accuracy: 1, "Forward skips 30 s on the iPhone")
        tap("watch.player.backward")
        waitForElapsed(near: initial + 15, accuracy: 1, "Back skips 15 s on the iPhone")
        tap("watch.player.options")
        XCTAssertTrue(app.descendants(matching: .any)["watch.options.route.phone"].appears(within: 5))
        XCTAssertFalse(app.buttons["watch.options.route.watch"].isSelected)
        tap("watch.options.upNext")
        tap("watch.phone.episode.forest-remembers")
        assertLabel("watch.player.title", "What the forest remembers")
        assertPlaying(true)
        screenshot("Phone playback")
    }

    @MainActor
    func testPlayOnMovesPlaybackToWatchAndBack() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        // The Watch row takes the checkmark once it plays; the iPhone row stays to move back.
        assertSelected(app.buttons["watch.options.route.watch"])
        XCTAssertTrue(app.buttons["watch.options.route.phone"].exists)
        // The Watch continues the iPhone's session, Up Next included.
        tap("watch.options.upNext")
        XCTAssertTrue(app.buttons["watch.upNext.episode.forest-remembers"].appears(within: 5))
        XCTAssertFalse(app.buttons["watch.upNext.episode.river-trail"].exists)
        tap("watch.back")
        tap("watch.back")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
        // The Watch keeps playing: a reachable iPhone doesn't take it back (the handoff waits 3 s).
        sleep(4)
        assertPlaying(true)
        tap("watch.player.options")
        XCTAssertTrue(app.buttons["watch.options.route.watch"].isSelected)
        tap("watch.options.route.phone")
        XCTAssertTrue(app.staticTexts["Plays on iPhone while it's in reach, to save Watch battery."]
            .appears(within: 10))
        XCTAssertFalse(app.buttons["watch.options.route.watch"].isSelected)
        // Back on the iPhone, the player's controls command the iPhone.
        tap("watch.back")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
        tap("watch.player.toggle")
        assertPlaying(false)
        tap("watch.player.toggle")
        assertPlaying(true)
    }

    /// When an episode ends on the Watch, the shared Up Next goes on there as it does on the iPhone.
    @MainActor
    func testWatchContinuesThroughUpNextWhenAnEpisodeEnds() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        assertSelected(app.buttons["watch.options.route.watch"])
        tap("watch.options.upNext")
        let upNext = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'watch.upNext.episode.'"))
        XCTAssertTrue(upNext.firstMatch.appears(within: 5))
        let next = upNext.firstMatch.identifier
        tap("watch.back")
        tap("watch.back")
        assertPlaying(true)
        // The fixture episode is two minutes long.
        for _ in 0..<4 { tap("watch.player.forward") }
        XCTAssertTrue(app.buttons["watch.player.title"].satisfies("label != %@", "Following the river trail",
                                                                  within: 15))
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.upNext")
        XCTAssertFalse(app.buttons[next].appears(within: 2), "\(next) should be playing, not up next")
    }

    /// The iPhone takes playback back but its answer never arrives: the Watch must not start again, or both
    /// devices play.
    @MainActor
    func testPlayOnBackToIPhoneWhoseAnswerIsLostKeepsTheWatchQuiet() {
        launch(flags: ["--watch-companion-fixture", "--watch-phone-answer-lost"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        assertSelected(app.buttons["watch.options.route.watch"])
        tap("watch.options.route.phone")
        XCTAssertTrue(app.staticTexts["iPhone didn't answer."].appears(within: 10))
        app.buttons["OK"].firstMatch.tap()
        // The iPhone route shows only while the Watch isn't playing itself.
        let phone = app.buttons["watch.options.route.phone"]
        assertSelected(phone, timeout: 5)
        XCTAssertFalse(app.buttons["watch.options.route.watch"].isSelected)
    }

    /// A real Watch needs headphones before it plays: without an output the move must leave the iPhone playing,
    /// still the route, and say why, rather than stop the iPhone with nothing playing anywhere.
    @MainActor
    func testPlayOnWithoutWatchAudioRouteKeepsTheIPhonePlaying() {
        launch(flags: ["--watch-companion-fixture", "--watch-no-audio-route"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        XCTAssertTrue(app.staticTexts["Connect Bluetooth headphones to play on Apple Watch. The iPhone keeps playing."]
            .appears(within: 10))
        app.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(app.buttons["watch.options.route.phone"].isSelected)
        XCTAssertFalse(app.buttons["watch.options.route.watch"].isSelected)
        tap("watch.back")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
    }

    /// A locked iPhone may never start its audio: choosing it must leave the Watch playing, still the route,
    /// with the reason shown.
    @MainActor
    func testPlayOnBackToSilentIPhoneKeepsWatchPlaying() {
        launch(flags: ["--watch-companion-fixture", "--watch-phone-silent"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        let watchRow = app.buttons["watch.options.route.watch"]
        assertSelected(watchRow)
        tap("watch.options.route.phone")
        XCTAssertTrue(app.staticTexts["iPhone didn't start playing."].appears(within: 10))
        app.buttons["OK"].firstMatch.tap()
        assertSelected(watchRow, timeout: 5)
        XCTAssertTrue(app.buttons["watch.options.route.phone"].exists)
        tap("watch.back")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)
    }

    /// The Watch sits on the player, playing because Play On chose it, when the listener picks the iPhone up and
    /// starts another episode (the fixture iPhone does so 12 s after the Watch's play, after an exchange timed out,
    /// which left the link reading unreachable, and pushes its snapshot as a live message). The open player must
    /// switch on its own, with no navigation: the iPhone's episode and play/pause state, the iPhone as the output
    /// that stays (it fell back to the Watch's own paused player 10 s later when the failed exchange still counted
    /// the iPhone as away), and its controls driving the iPhone.
    @MainActor
    func testIPhoneStartingWhileTheWatchPlaysSwitchesTheOpenPlayerToTheIPhone() {
        launch(flags: ["--watch-companion-fixture", "--watch-phone-starts-later"])
        tap("watch.episode.river-trail")
        tap("watch.episode.play")
        assertPlaying(true)
        tap("watch.player.options")
        tap("watch.options.route.watch")
        assertSelected(app.buttons["watch.options.route.watch"])
        tap("watch.back")
        assertLabel("watch.player.title", "Following the river trail")
        assertPlaying(true)

        // From here on nothing is tapped until the player has switched by itself.
        XCTAssertTrue(app.buttons["watch.player.title"].satisfies("label == %@", "What the forest remembers",
                                                                  within: 25), "The open player never switched")
        assertPlaying(true)
        // Past the 10 s the Watch holds the route for an iPhone that reads unreachable.
        sleep(12)
        assertLabel("watch.player.title", "What the forest remembers")
        assertPlaying(true)
        XCTAssertFalse(app.staticTexts["watch.phone.error"].exists)
        // The controls command the iPhone: it pauses and resumes. A Watch still the route would play its own item.
        tap("watch.player.toggle")
        assertPlaying(false)
        tap("watch.player.toggle")
        assertPlaying(true)
    }

    @MainActor
    func testPlaybackSpeedCommandsReachableIPhone() {
        launch(flags: ["--watch-companion-fixture"])
        tap("watch.nowPlaying")
        tap("watch.player.options")
        tap("watch.options.speed")
        let picker = app.descendants(matching: .any)["watch.speed.picker"]
        XCTAssertTrue(picker.appears(within: 5))
        let turned = rotateCrown(delta: -0.15) { picker.value as? String != "1×" }
        XCTAssertTrue(turned, "The Crown never changed the speed from \(picker.value as? String ?? "nothing")")
        let chosen = picker.value as? String ?? ""
        sleep(1)
        tap("watch.back")
        XCTAssertTrue(app.buttons["watch.options.speed"].appears(within: 5))
        XCTAssertTrue(app.buttons["watch.options.speed"].satisfies("label CONTAINS %@", chosen, within: 5), chosen)
    }

    /// A command sent while the link is down (as on a wrist raise) shows why it failed, but only until the iPhone is
    /// heard from again: the error used to stay over the player while the iPhone's progress kept arriving.
    @MainActor
    func testLinkErrorClearsWhenTheIPhoneIsHeardFromAgain() {
        launch(flags: ["--watch-companion-fixture", "--watch-link-down-once"])
        tap("watch.nowPlaying")
        tap("watch.player.forward")
        XCTAssertTrue(app.staticTexts["watch.phone.error"].appears(within: 5))
        // Nothing is tapped: the iPhone's next snapshot alone clears it.
        XCTAssertTrue(app.staticTexts["watch.phone.error"].disappears(within: 10))
        XCTAssertTrue(app.buttons["watch.player.title"].appears(within: 5))
    }
}

/// A fresh install with no subscriptions or session.
final class WatchEmptyStateUITests: WatchUITestCase, @unchecked Sendable {
    @MainActor
    func testNowPlayingHiddenUntilASessionExists() {
        launch(scenario: "empty", expectsSession: false)
        XCTAssertTrue(app.staticTexts["Your podcasts, here"].exists)
        XCTAssertFalse(app.buttons["watch.nowPlaying"].exists)
    }
}
