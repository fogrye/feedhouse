import XCTest

final class GroupDetailUITests: GroupsUITestCase, @unchecked Sendable {
    /// Play First puts the group at the head of Up Next and the detail says "In plan · 1st" with Play Now.
    @MainActor
    func testWhatHappensWhenTechNewsIsPlayedFirst() {
        launchGroups()

        step("The detail lists the rules and the podcasts") {
            openGroupFromLibrary("Tech News")
            waitForLabel(detailSubtitle(), equalTo: "3 podcasts")
            XCTAssertEqual(element("group.detail.play").label, "Play First")
            XCTAssertEqual(element("group.detail.episodeOrder").value as? String, "Newest first")
            XCTAssertEqual(element("group.detail.rotation").value as? String, "One per podcast")
            XCTAssertEqual(element("group.detail.played").value as? String, "Skip")
            let list = element("group.detail.list")
            scroll(to: element("group.detail.podcast.Decoder"), in: list)
            XCTAssertTrue(element("group.detail.podcast.The Vergecast").exists)
            XCTAssertTrue(element("group.detail.podcast.Hard Fork").exists)
            scrollToTop(of: list, until: detailSubtitle())
        }

        step("Play First leads Up Next with the group") {
            let play = element("group.detail.play")
            XCTAssertTrue(isVisible(play, avoidingDock: true), "Play First is out of view")
            play.tap()
            waitForLabel(detailSubtitle(), equalTo: "In plan · 1st")
            waitForLabel(element("group.detail.play"), equalTo: "Play Now")

            openUpNext()
            waitForLabel(app.staticTexts["queue.subtitle"], equalTo: "12 episodes · 10 h 26 m")
            let sequence = queueSequence()
            XCTAssertEqual(sequence.first, "section:Tech News", "\(sequence)")
            assertOrder(sequence, ["section:Tech News", "row:decoder-08", "section:addedByYou"])
        }

        step("Back on the detail the group is in the plan") {
            selectTab("Library")
            waitForLabel(detailSubtitle(), equalTo: "In plan · 1st")
            XCTAssertEqual(element("group.detail.play").label, "Play Now")
        }
    }

    /// Mark All as Played empties the lineup behind an Undo toast; Undo brings it back.
    @MainActor
    func testWhatHappensWhenTechNewsIsMarkedAsPlayedAndUndone() {
        launchGroups()
        openGroupFromLibrary("Tech News")
        waitForLabel(detailSubtitle(), equalTo: "3 podcasts")

        step("Mark All as Played shows a toast and empties the lineup") {
            element("group.detail.more").tap()
            let markPlayed = app.buttons["group.detail.markPlayed"]
            XCTAssertTrue(markPlayed.waitForExistence(timeout: 5))
            markPlayed.tap()
            let toast = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "Marked ", "as played")
            ).firstMatch
            XCTAssertTrue(toast.waitForExistence(timeout: 10), "Missing the Marked … as played toast")
            waitForLabel(detailSubtitle(), equalTo: "3 podcasts · All caught up")
            let play = element("group.detail.play")
            waitForLabel(play, equalTo: "Nothing to Play")
            XCTAssertFalse(play.isEnabled)
        }

        step("Undo restores the lineup") {
            let undo = app.buttons["group.detail.undoToast.undo"]
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            // The toast floats above the playback dock instead of behind it.
            XCTAssertTrue(isVisible(undo, avoidingDock: true), "The toast sits behind the dock")
            undo.tap()
            waitForLabel(detailSubtitle(), equalTo: "3 podcasts")
            let play = element("group.detail.play")
            waitForLabel(play, equalTo: "Play First")
            XCTAssertTrue(play.isEnabled)
        }
    }

    /// The "Show on Up Next bar" switch removes the group's chip from Up Next and puts it back.
    @MainActor
    func testWhatHappensWhenAGroupIsHiddenFromTheUpNextBar() {
        launchGroups()
        openGroupFromLibrary("Tech News")
        let list = element("group.detail.list")

        step("Switching the bar off removes the chip") {
            let pin = element("group.detail.pinToggle")
            scroll(to: pin, in: list)
            XCTAssertEqual(pin.value as? String, "1")
            flip(pin)
            waitForValue(pin, "0")

            openUpNext()
            XCTAssertTrue(chip("Tech News").waitForNonExistence(timeout: 5), "The chip should be gone")
            XCTAssertTrue(chip("Interviews").exists)
            XCTAssertTrue(chip("allGroups").exists, "Hidden groups stay reachable through All groups")
        }

        step("Switching it on again restores the chip") {
            selectTab("Library")
            let pin = element("group.detail.pinToggle")
            scroll(to: pin, in: list)
            waitForValue(pin, "0")
            flip(pin)
            waitForValue(pin, "1")

            openUpNext()
            XCTAssertTrue(chip("Tech News").waitForExistence(timeout: 5), "The chip should be back")
            XCTAssertFalse(chip("Science").exists, "Science stays hidden")
        }
    }

    /// Group Settings: Episode order and Queue rotation change the detail, the name can be edited, and the choices
    /// survive a relaunch.
    @MainActor
    func testWhatHappensWhenGroupSettingsAreChanged() {
        launchGroups()
        openGroupFromLibrary("Tech News")

        step("Group Settings opens from the More menu") {
            openSettings()
            XCTAssertEqual(element("group.settings.podcasts").value as? String, "3 podcasts")
        }

        step("Episode order Oldest first updates the detail subtitle") {
            let order = element("group.settings.episodeOrder")
            XCTAssertTrue(order.waitForExistence(timeout: 5))
            XCTAssertTrue(describe(order).contains("Newest first"), describe(order))
            order.tap()
            tapMenuChoice("Oldest first")
            waitUntil("Episode order should read Oldest first: \(describe(order))") {
                self.describe(order).contains("Oldest first")
            }
        }

        step("Queue rotation keeps the chosen option") {
            element("group.settings.rotation").tap()
            let byDate = element("group.rotation.byReleaseDate")
            XCTAssertTrue(byDate.waitForExistence(timeout: 5))
            XCTAssertEqual(element("group.rotation.onePerPodcast").value as? String, "Selected")
            byDate.tap()
            waitForValue(byDate, "Selected")
            waitForValue(element("group.rotation.onePerPodcast"), "Not selected")
            goBack()
            let rotation = element("group.settings.rotation")
            waitUntil("Queue rotation should read By release date: \(describe(rotation))") {
                self.describe(rotation).contains("By release date")
            }
        }

        step("Episode filters: Per podcast Latest only leads the summary") {
            element("group.settings.filters").tap()
            let perPodcast = element("group.filters.perPodcast")
            XCTAssertTrue(perPodcast.waitForExistence(timeout: 5))
            perPodcast.tap()
            tapMenuChoice("Latest only")
            goBack()
            let filters = element("group.settings.filters")
            waitUntil("Episode filters should lead with Latest only: \(describe(filters))") {
                self.describe(filters).contains("Latest only")
            }
        }

        step("Group name renames the group") {
            element("group.settings.name").tap()
            let field = element("group.name.field")
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            let focused = NSPredicate(format: "hasKeyboardFocus == true")
            waitUntil("The name field should have focus") { focused.evaluate(with: field) }
            let current = (field.value as? String) ?? "Tech News"
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            field.typeText("Tech Briefing\n")
            XCTAssertTrue(field.waitForNonExistence(timeout: 5), "Submitting should leave the rename screen")
        }

        step("The detail shows the new name and rules") {
            goBack()
            XCTAssertTrue(app.navigationBars["Tech Briefing"].waitForExistence(timeout: 5))
            waitForLabel(detailSubtitle(), equalTo: "3 podcasts")
            XCTAssertEqual(element("group.detail.episodeOrder").value as? String, "Oldest first")
            XCTAssertEqual(element("group.detail.rotation").value as? String, "By release date")
        }

        step("The Library shelf carries the new name, and it survives a relaunch") {
            goBack()
            XCTAssertTrue(element("library.group.Tech Briefing").waitForExistence(timeout: 5))
            XCTAssertFalse(element("library.group.Tech News").exists)

            relaunchPreservingState()
            openGroupFromLibrary("Tech Briefing")
            waitForLabel(detailSubtitle(), equalTo: "3 podcasts")
            openSettings()
            element("group.settings.rotation").tap()
            waitForValue(element("group.rotation.byReleaseDate"), "Selected")
        }
    }

    /// Delete Group in the settings asks for confirmation, then lands back at the Library without that card.
    @MainActor
    func testWhatHappensWhenAGroupIsDeletedFromItsSettings() {
        launchGroups()
        openGroupFromLibrary("Tech News")
        openSettings()

        step("Cancelling the confirmation keeps the group") {
            let delete = element("group.settings.delete")
            scroll(to: delete, in: element("group.settings.form"))
            delete.tap()
            let cancel = app.alerts.buttons.matching(
                NSPredicate(format: "identifier == %@ OR label == %@", "group.settings.delete.cancel", "Cancel")
            ).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertTrue(element("group.settings.form").exists)
        }

        step("Confirming deletes it and returns to the Library") {
            element("group.settings.delete").tap()
            let confirm = app.alerts.buttons.matching(
                NSPredicate(format: "identifier == %@ OR label == %@", "group.settings.delete.confirm", "Delete Group")
            ).firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            confirm.tap()
            XCTAssertTrue(element("library.filter").waitForExistence(timeout: 5), "Should be back at the Library root")
            XCTAssertTrue(element("library.groups").waitForExistence(timeout: 5))
            XCTAssertTrue(element("library.group.Design & Architecture").waitForExistence(timeout: 5))
            XCTAssertTrue(element("library.group.Tech News").waitForNonExistence(timeout: 5), "The card should be gone")
        }

        step("Up Next no longer offers the group") {
            openUpNext()
            XCTAssertTrue(chip("Tech News").waitForNonExistence(timeout: 5))
            XCTAssertTrue(chip("Interviews").exists)
        }
    }

    // MARK: Helpers

    @MainActor
    private func openSettings(file: StaticString = #filePath, line: UInt = #line) {
        element("group.detail.more").tap()
        let settings = app.buttons["group.detail.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5), file: file, line: line)
        settings.tap()
        XCTAssertTrue(element("group.settings.form").waitForExistence(timeout: 5), "Group Settings didn't open", file: file, line: line)
    }

    /// Switches a labelled toggle by its switch, at the trailing edge of the row.
    @MainActor
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    /// A row's label and value together.
    @MainActor
    private func describe(_ element: XCUIElement) -> String {
        guard element.exists else { return "missing" }
        return "\(element.label) \(element.value as? String ?? "")"
    }
}
