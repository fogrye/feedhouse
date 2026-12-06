import XCTest

final class UpNextPlanUITests: GroupsUITestCase, @unchecked Sendable {
    override func setUp() {
        super.setUp()
        // These journeys scroll and tap through a nine-podcast queue; a shared CI runner takes about twice as long as a
        // laptop, which is more than the two-minute local default. 300 s is never stricter than the CI default that
        // scripts/validate.py passes (test_allowance()).
        executionTimeAllowance = 300
    }

    /// Tech News then Interviews on the Up Next bar lay the queue out in that order and fill their sections with what
    /// their rules admit; the rest is "Not in your plan" until the Then row plays everything else.
    @MainActor
    func testWhatHappensWhenGroupsAreChosenInOrderOnTheUpNextBar() {
        launchGroups()

        step("Up Next offers the pinned groups, none chosen, then All groups") {
            openUpNext()
            for name in ["Tech News", "Design & Architecture", "Interviews"] {
                XCTAssertTrue(chip(name).waitForExistence(timeout: 5), "Missing chip \(name)")
                XCTAssertFalse(chip(name).isSelected, "\(name) shouldn't be chosen yet")
            }
            XCTAssertFalse(chip("Science").exists, "Science isn't pinned")
            XCTAssertFalse(clearPlanButton.exists, "✕ only leads the bar while a plan is chosen")
            XCTAssertEqual(chip("allGroups").label, "All groups")
            XCTAssertLessThan(
                frame(of: chip("Interviews"))?.maxX ?? .infinity, frame(of: chip("allGroups"))?.minX ?? 0,
                "All groups ends the bar"
            )
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "9 episodes · 9 h 14 m")
        }

        var plannedRows = Set<String>()
        step("Choosing Tech News then Interviews orders the sections that way") {
            tapChip("Tech News")
            waitUntil("Tech News should be first in the plan") {
                self.chip("Tech News").label.hasPrefix("Tech News, number 1 in plan")
            }
            tapChip("Interviews")
            waitUntil("Interviews should be second in the plan") {
                self.chip("Interviews").label.hasPrefix("Interviews, number 2 in plan")
            }
            XCTAssertTrue(clearPlanButton.waitForExistence(timeout: 5), "✕ should lead the bar once a plan is chosen")
            XCTAssertLessThan(
                frame(of: clearPlanButton)?.maxX ?? .infinity, frame(of: chip("Tech News"))?.minX ?? 0,
                "✕ leads the chosen groups"
            )
            waitForLabel(
                app.staticTexts["queue.subtitle"], equalTo: "8 episodes · 6 h 13 m"
            )

            let sequence = queueSequence()
            XCTAssertEqual(
                sequence.filter { $0.hasPrefix("section:") },
                ["section:Tech News", "section:Interviews", "section:notInPlan"]
            )
            // Decoder's 54-minute episode fits Tech News' 60-minute filter. Interviews are oldest first and take
            // turns across podcasts: Design Matters, then Longform, then Design Matters' remaining episodes.
            assertOrder(
                sequence,
                [
                    "section:Tech News", "row:decoder-08", "section:Interviews", "row:designmatters-07",
                    "row:longform-10", "row:designmatters-08", "row:designmatters-09", "section:notInPlan"
                ]
            )
            // Episodes over an hour fail the Tech News filter, so they aren't in the plan.
            for guid in ["vergecast-08", "vergecast-07", "hardfork-07"] {
                assertOrder(sequence, ["section:notInPlan", "row:\(guid)"])
            }
            plannedRows = Set(sequence.filter { $0.hasPrefix("row:") })
            XCTAssertGreaterThanOrEqual(plannedRows.count, 9)
        }

        step("Playing everything else replaces Not in your plan with Everything else") {
            let after = element("queue.plan.after")
            scrollQueue(to: after)
            XCTAssertEqual(after.label, "After Interviews")
            XCTAssertEqual(after.value as? String, "Stop playing")
            after.tap()
            tapMenuChoice("Play everything else")
            waitUntil("After the plan should read Play everything else") {
                self.element("queue.plan.after").value as? String == "Play everything else"
            }
            let everythingElse = element("queue.plan.section.everythingElse")
            scrollQueue(to: everythingElse)
            XCTAssertTrue(everythingElse.exists)
            XCTAssertFalse(element("queue.plan.section.notInPlan").exists)
            scrollQueueToTop()
            // The six the listener queued, plus the three more Everything else's rules admit.
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "17 episodes · 14 h 29 m")
        }
    }

    /// The plan, including Stop after it, survives a relaunch; ✕ clears it with Undo, and ⋯ Clear Play Order takes the
    /// groups' own episodes back out of Up Next, keeping the listener's.
    @MainActor
    func testWhatHappensToThePlanAfterARelaunchAndWhenItIsCleared() {
        launchGroups("--feedhouse-groups-plan")

        step("Stopping after the plan changes the sentence") {
            openUpNext()
            waitForLabel(
                app.staticTexts["queue.subtitle"], equalTo: "14 episodes · 10 h 27 m"
            )
            let after = element("queue.plan.after")
            scrollQueue(to: after)
            after.tap()
            tapMenuChoice("Stop after Interviews")
            waitUntil("After the plan should read Stop playing") {
                self.element("queue.plan.after").value as? String == "Stop playing"
            }
        }

        step("The plan survives a relaunch") {
            relaunchPreservingState()
            openUpNext()
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "8 episodes · 6 h 13 m")
            waitForSelection(chip("Tech News"), true)
            waitForSelection(chip("Interviews"), true)
            XCTAssertTrue(clearPlanButton.exists)
        }

        step("✕ clears the plan, and Undo puts it back with Stop after it") {
            revealHorizontally(clearPlanButton, atY: groupsBarMidY)
            clearPlanButton.tap()
            let toast = element("queue.plan.undoToast")
            XCTAssertTrue(toast.waitForExistence(timeout: 5), "Missing the Undo toast")
            XCTAssertTrue(app.staticTexts["Play order cleared"].exists)
            XCTAssertTrue(clearPlanButton.waitForNonExistence(timeout: 5), "✕ leaves with the plan")
            XCTAssertFalse(chip("Tech News").isSelected)
            element("queue.plan.undoToast.undo").tap()
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "8 episodes · 6 h 13 m")
            waitForSelection(chip("Tech News"), true)
            waitForSelection(chip("Interviews"), true)
            XCTAssertTrue(clearPlanButton.waitForExistence(timeout: 5))
        }

        step("Clear Play Order in ⋯ clears the plan and takes the groups' episodes back, keeping the listener's") {
            // Stopping after the plan left only the listener's entries under Not in your plan.
            let before = queueSequence()
            let listeners = Set(before.drop { $0 != "section:notInPlan" }.filter { $0.hasPrefix("row:") })
            XCTAssertEqual(listeners.count, 3, "\(before)")
            app.buttons["queue.more"].tap()
            let clear = app.buttons["queue.clearPlan"]
            XCTAssertTrue(clear.waitForExistence(timeout: 5), "Missing Clear Play Order")
            clear.tap()
            XCTAssertTrue(clearPlanButton.waitForNonExistence(timeout: 5), "✕ leaves with the plan")
            XCTAssertFalse(chip("Tech News").isSelected)
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "3 episodes · 2 h 11 m")
            let sequence = queueSequence()
            XCTAssertTrue(sequence.filter { $0.hasPrefix("section:") }.isEmpty, "\(sequence)")
            XCTAssertEqual(Set(sequence.filter { $0.hasPrefix("row:") }), listeners)
        }

        step("Clearing Up Next leaves an empty Up Next without the groups bar") {
            XCTAssertTrue(chip("Tech News").exists)
            app.buttons["queue.more"].tap()
            let clear = app.buttons["queue.clear"]
            XCTAssertTrue(clear.waitForExistence(timeout: 5), "Missing Clear")
            clear.tap()
            app.buttons["queue.clear.confirm"].firstMatch.tap()
            XCTAssertTrue(element("queue.empty").waitForExistence(timeout: 5))
            XCTAssertTrue(chip("Tech News").waitForNonExistence(timeout: 5), "No chips with nothing queued")
            XCTAssertFalse(chip("allGroups").exists)
        }
    }

    /// The Groups sheet: tapping a group plans it (number on its row, chip on the bar), pins add and remove chips,
    /// and a group with nothing to play sits under "Caught up".
    @MainActor
    func testWhatHappensWhenGroupsArePlannedAndPinnedFromTheGroupsSheet() {
        launchGroups()
        openUpNext()

        step("Tapping Science in the sheet adds it to the plan") {
            XCTAssertFalse(chip("Science").exists, "Science isn't pinned")
            openGroupsSheet()
            XCTAssertTrue(element("queue.groups.note").exists)
            let science = element("queue.groups.row.Science")
            XCTAssertTrue(science.waitForExistence(timeout: 5))
            XCTAssertTrue(science.label.hasSuffix("not in plan"), science.label)
            science.tap()
            waitUntil("Science should carry plan number 1") { science.label.hasSuffix("number 1 in plan") }
            closeGroupsSheet()
            waitUntil("Science should appear on the bar as the first plan group") {
                self.chip("Science").exists && self.chip("Science").label.hasPrefix("Science, number 1 in plan")
            }
            waitForSelection(chip("Science"), true)
            XCTAssertTrue(clearPlanButton.exists)
        }

        step("Pins add and remove chips, and Sports is caught up") {
            openGroupsSheet()
            let note = element("queue.groups.note")
            let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
            note.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: top, withVelocity: .default, thenHoldForDuration: 0)

            let caughtUp = app.staticTexts["Caught up · nothing to play"]
            XCTAssertTrue(caughtUp.waitForExistence(timeout: 5), "Missing the caught-up section")
            let sports = element("queue.groups.row.Sports")
            let science = element("queue.groups.row.Science")
            XCTAssertTrue(sports.waitForExistence(timeout: 5))
            XCTAssertEqual(sports.label, "Sports, Played everything")
            XCTAssertGreaterThanOrEqual(sports.frame.minY, caughtUp.frame.maxY - 1)
            XCTAssertLessThanOrEqual(science.frame.maxY, caughtUp.frame.minY + 1)

            let pinSports = element("queue.groups.pin.Sports")
            XCTAssertEqual(pinSports.label, "Pin Sports to Up Next")
            pinSports.tap()
            waitForLabel(pinSports, equalTo: "Unpin Sports from Up Next")

            let pinDesign = element("queue.groups.pin.Design & Architecture")
            XCTAssertEqual(pinDesign.label, "Unpin Design & Architecture from Up Next")
            pinDesign.tap()
            waitForLabel(pinDesign, equalTo: "Pin Design & Architecture to Up Next")

            closeGroupsSheet()
            XCTAssertTrue(chip("Sports").waitForExistence(timeout: 5), "A pinned group should get a chip")
            XCTAssertFalse(chip("Sports").isSelected)
            XCTAssertTrue(chip("Design & Architecture").waitForNonExistence(timeout: 5), "An unpinned group loses its chip")
            XCTAssertTrue(chip("allGroups").exists)
            XCTAssertTrue(chip("Tech News").exists)
            XCTAssertTrue(chip("Interviews").exists)
        }

        step("Clear in the sheet empties the plan") {
            openGroupsSheet()
            let clear = element("queue.groups.clear")
            XCTAssertTrue(clear.waitForExistence(timeout: 5), "The sheet offers Clear while a plan is chosen")
            clear.tap()
            let science = element("queue.groups.row.Science")
            waitUntil("Science should leave the plan") { science.label.hasSuffix("not in plan") }
            XCTAssertTrue(clear.waitForNonExistence(timeout: 5), "Clear leaves with the plan")
            closeGroupsSheet()
            XCTAssertTrue(clearPlanButton.waitForNonExistence(timeout: 5))
            XCTAssertTrue(chip("Science").waitForNonExistence(timeout: 5), "Science isn't pinned")
        }
    }

    /// With 23 groups the Groups sheet offers a search field that filters its rows.
    @MainActor
    func testWhatHappensWhenSearchingTheGroupsSheetWithManyGroups() {
        launchGroups("--feedhouse-groups-many")
        openUpNext()

        step("Only the pinned groups have chips; the rest are behind All groups") {
            XCTAssertTrue(chip("Tech News").waitForExistence(timeout: 5))
            XCTAssertFalse(chip("Quick Hits").exists, "Quick Hits isn't pinned")
            XCTAssertTrue(chip("allGroups").exists)
        }

        step("The search field filters the rows") {
            openGroupsSheet()
            XCTAssertTrue(element("queue.groups.row.Tech News").waitForExistence(timeout: 5))
            let search = app.textFields["Search 23 groups"]
            XCTAssertTrue(search.waitForExistence(timeout: 5), "Missing the group search field")
            typeText("Quick", into: search)
            XCTAssertTrue(element("queue.groups.row.Quick Hits").waitForExistence(timeout: 5))
            XCTAssertTrue(element("queue.groups.row.Tech News").waitForNonExistence(timeout: 5))
            XCTAssertFalse(element("queue.groups.row.Weekend Long Reads").exists)

            let clear = app.buttons["Clear text"]
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            clear.tap()
            XCTAssertTrue(element("queue.groups.row.Tech News").waitForExistence(timeout: 5))
        }
    }

    /// Without a play order the Then row decides where new episodes go, and its menu opens Everything Else Settings.
    @MainActor
    func testWhatHappensWhenNewEpisodesAreAddedWithoutAPlayOrder() {
        launchGroups()
        openUpNext()

        let subtitle = app.staticTexts["queue.subtitle"]
        var waiting = ""
        step("The Then row says new episodes wait in New Releases") {
            let after = element("queue.plan.after")
            XCTAssertTrue(after.waitForExistence(timeout: 5), "Missing the Then row")
            XCTAssertEqual(after.label, "New episodes")
            XCTAssertEqual(after.value as? String, "Wait in New Releases")
            waiting = subtitle.label
        }

        step("Add to Up Next brings the new episodes in") {
            element("queue.plan.after").tap()
            tapMenuChoice("Add to Up Next")
            waitUntil("Up Next should grow") { subtitle.label != waiting }
            XCTAssertEqual(element("queue.plan.after").value as? String, "Add to Up Next")
        }

        step("Everything Else Settings opens from the same menu") {
            element("queue.plan.after").tap()
            tapMenuChoice("Everything Else Settings")
            XCTAssertTrue(element("everythingElse.episodeOrder").waitForExistence(timeout: 5))
            element("everythingElse.done").tap()
        }
    }

    /// The player's Up Next panel shows the group sections without a plan sentence; the mini player says "from <Group>"
    /// only while the playing episode belongs to a plan group.
    @MainActor
    func testWhatHappensInThePlayerQueueAndMiniPlayerWithAPlan() {
        launchGroups("--feedhouse-groups-plan")
        let mini = app.buttons["player.mini"]

        step("The paused Hard Fork episode belongs to the plan's Tech News") {
            XCTAssertTrue(mini.waitForExistence(timeout: 5))
            waitForLabel(mini, containing: "Hard Fork · from Tech News")
        }

        step("The player's queue panel shows the plan") {
            let player = openPlayer()
            let queueButton = app.buttons["player.queue"]
            reveal(queueButton, in: player)
            queueButton.tap()
            let expanded = element("player.queue.expanded")
            XCTAssertTrue(expanded.waitForExistence(timeout: 5))

            let header = element("player.queue.header")
            XCTAssertTrue(header.waitForExistence(timeout: 5))
            XCTAssertTrue(header.label.hasPrefix("Up Next, "), header.label)
            let techNews = element("player.queue.section.Tech News")
            let interviews = element("player.queue.section.Interviews")
            XCTAssertTrue(techNews.waitForExistence(timeout: 5))
            XCTAssertTrue(interviews.waitForExistence(timeout: 5))
            XCTAssertLessThan(techNews.frame.minY, interviews.frame.minY)

            let panel = app.descendants(matching: .any).matching(identifier: "queue.list")
                .allElementsBoundByIndex.first { expanded.frame.intersects($0.frame) }
            XCTAssertNotNil(panel, "Missing the panel's list")
            if let panel {
                scroll(
                    to: element("player.queue.section.everythingElse"), in: panel, topInset: 0, avoidingDock: false
                )
                XCTAssertTrue(element("player.queue.after").exists)
            }
            minimizePlayer()
        }

        step("Playing an episode outside the plan drops “from …”; Hard Fork goes back into Tech News") {
            openUpNext()
            let play = app.buttons["Play Sidewalk bumps now"]
            scrollQueue(to: play)
            play.tap()
            waitForLabel(mini, equalTo: "Sidewalk bumps, 99% Invisible")

            let interrupted = app.buttons["Play The week the feeds broke now"]
            scrollQueue(to: interrupted)
            let techNews = element("queue.plan.section.Tech News")
            XCTAssertTrue(techNews.waitForExistence(timeout: 5))
            XCTAssertLessThan(techNews.frame.minY, interrupted.frame.minY)
            XCTAssertFalse(element("queue.plan.section.playingNext").exists, "No Playing Next head for it")
            attachScreenshot(named: "Interrupted Hard Fork back in Tech News")
        }

        step("Playing Tech News' Decoder episode says “from Tech News”; Sidewalk bumps goes back on top") {
            let play = app.buttons["Play The platform and its people now"]
            scrollQueue(to: play)
            play.tap()
            waitForLabel(mini, equalTo: "The platform and its people, Decoder · from Tech News")

            let interrupted = app.buttons["Play Sidewalk bumps now"]
            scrollQueue(to: interrupted)
            let playingNext = element("queue.plan.section.playingNext")
            XCTAssertTrue(playingNext.waitForExistence(timeout: 5))
            XCTAssertLessThan(playingNext.frame.minY, interrupted.frame.minY)
            XCTAssertLessThan(interrupted.frame.minY - playingNext.frame.maxY, 60, "First in Playing Next")
            attachScreenshot(named: "Interrupted Sidewalk bumps first in Playing Next")
        }

        step("Playing Hard Fork, Tech News' last queued episode, keeps the interrupted Decoder in Tech News") {
            let play = app.buttons["Play The week the feeds broke now"]
            scrollQueue(to: play)
            play.tap()
            waitForLabel(mini, equalTo: "The week the feeds broke, Hard Fork · from Tech News")

            let interrupted = app.buttons["Play The platform and its people now"]
            scrollQueue(to: interrupted)
            let techNews = element("queue.plan.section.Tech News")
            XCTAssertTrue(techNews.waitForExistence(timeout: 5), "Tech News should still have Decoder")
            XCTAssertLessThan(techNews.frame.minY, interrupted.frame.minY)
            XCTAssertLessThan(interrupted.frame.minY - techNews.frame.maxY, 60, "First in Tech News")
            scrollQueueToTop()
            // Decoder, back in its group, and the three more episodes the group's rules admit.
            XCTAssertTrue(chip("Tech News").label.hasPrefix("Tech News, number 1 in plan, 4"), chip("Tech News").label)
            attachScreenshot(named: "Interrupted Decoder stays in Tech News")
        }

        step("Clearing the plan drops “from …” again") {
            revealHorizontally(clearPlanButton, atY: groupsBarMidY)
            clearPlanButton.tap()
            waitForLabel(mini, equalTo: "The week the feeds broke, Hard Fork")
        }
    }
}
