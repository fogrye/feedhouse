import XCTest

final class AddToGroupUITests: GroupsUITestCase, @unchecked Sendable {
    /// Every fixture podcast starts in a group; Radiolab leaves Science, joins Design & Architecture, and then shows
    /// up in that group's detail.
    @MainActor
    func testWhatHappensWhenAPodcastIsAddedToAnotherGroup() {
        launchGroups()
        openPodcastFromLibrary("Radiolab")

        step("The sheet lists the groups with Radiolab's membership") {
            openAddToGroup()
            waitForLabel(element("addToGroup.header"), equalTo: "Radiolab · In 1 Group")
            XCTAssertEqual(element("addToGroup.row.Science").value as? String, "Selected")
            for name in ["Tech News", "Design & Architecture", "Interviews", "Sports"] {
                XCTAssertEqual(element("addToGroup.row.\(name)").value as? String, "Not selected", name)
            }
            XCTAssertTrue(element("addToGroup.footer").exists)
            XCTAssertTrue(element("addToGroup.new").exists)
        }

        step("Toggling groups updates the count in the header") {
            element("addToGroup.row.Science").tap()
            waitForLabel(element("addToGroup.header"), equalTo: "Radiolab · In 0 Groups")
            waitForValue(element("addToGroup.row.Science"), "Not selected")
            element("addToGroup.row.Design & Architecture").tap()
            waitForLabel(element("addToGroup.header"), equalTo: "Radiolab · In 1 Group")
            waitForValue(element("addToGroup.row.Design & Architecture"), "Selected")
        }

        step("Done closes the sheet") {
            element("addToGroup.done").tap()
            XCTAssertTrue(element("addToGroup.sheet").waitForNonExistence(timeout: 5))
        }

        step("The group's detail lists the podcast") {
            openGroupFromLibrary("Design & Architecture")
            waitForLabel(detailSubtitle(), equalTo: "4 podcasts · Newest first · One per podcast")
            scroll(to: element("group.detail.podcast.Radiolab"), in: element("group.detail.list"))
        }
    }

    /// Cancel leaves the membership alone.
    @MainActor
    func testWhatHappensWhenAddToGroupIsCancelled() {
        launchGroups()
        openPodcastFromLibrary("Radiolab")
        openAddToGroup()

        element("addToGroup.row.Tech News").tap()
        waitForLabel(element("addToGroup.header"), equalTo: "Radiolab · In 2 Groups")
        element("addToGroup.cancel").tap()
        XCTAssertTrue(element("addToGroup.sheet").waitForNonExistence(timeout: 5))

        openAddToGroup()
        waitForLabel(element("addToGroup.header"), equalTo: "Radiolab · In 1 Group")
        XCTAssertEqual(element("addToGroup.row.Tech News").value as? String, "Not selected")
    }

    /// New Group… closes the sheet and opens New Group with the podcast already picked.
    @MainActor
    func testWhatHappensWhenNewGroupIsChosenInTheAddToGroupSheet() {
        launchGroups()
        openPodcastFromLibrary("Radiolab")
        openAddToGroup()

        element("addToGroup.new").tap()
        XCTAssertTrue(element("addToGroup.sheet").waitForNonExistence(timeout: 5))
        let name = element("newGroup.name")
        XCTAssertTrue(name.waitForExistence(timeout: 5), "New Group didn't open")
        waitForLabel(element("newGroup.selectedCount"), equalTo: "Podcasts · 1 Selected")
        let list = element("newGroup.list")
        let radiolab = element("newGroup.podcast.Radiolab")
        scroll(to: radiolab, in: list)
        XCTAssertEqual(radiolab.value as? String, "Selected")
        let create = element("newGroup.create")
        scroll(to: create, in: list)
        XCTAssertFalse(create.isEnabled, "Create needs a name")
    }

    /// A followed podcast in no group that shares a category with one offers "Add to <Group>?"; Add joins it.
    @MainActor
    func testWhatHappensWhenAGroupSuggestionBannerIsAccepted() {
        launchGroups()
        openPodcastFromLibrary("The Urbanist")

        step("A grouped podcast shows no banner") {
            XCTAssertFalse(element("podcast.groupSuggestion").exists)
        }

        step("Leaving its only group makes the banner offer Interviews") {
            openAddToGroup()
            element("addToGroup.row.Design & Architecture").tap()
            waitForLabel(element("addToGroup.header"), equalTo: "The Urbanist · In 0 Groups")
            element("addToGroup.done").tap()
            XCTAssertTrue(element("addToGroup.sheet").waitForNonExistence(timeout: 5))
            XCTAssertTrue(element("podcast.groupSuggestion").waitForExistence(timeout: 5), "Missing the suggestion banner")
            XCTAssertTrue(app.staticTexts["Add to Interviews?"].exists)
            XCTAssertTrue(app.staticTexts["Matches its Society & Culture podcasts"].exists)
            XCTAssertEqual(element("podcast.groupSuggestion.add").label, "Add to Interviews")
        }

        step("Add puts the podcast in the group and the banner goes away") {
            element("podcast.groupSuggestion.add").tap()
            XCTAssertTrue(element("podcast.groupSuggestion").waitForNonExistence(timeout: 5), "The banner should disappear")
            openAddToGroup()
            waitForLabel(element("addToGroup.header"), equalTo: "The Urbanist · In 1 Group")
            XCTAssertEqual(element("addToGroup.row.Interviews").value as? String, "Selected")
            element("addToGroup.cancel").tap()
            XCTAssertTrue(element("addToGroup.sheet").waitForNonExistence(timeout: 5))
        }
    }

    /// The banner's ✕ hides it for that podcast, and the choice survives a relaunch.
    @MainActor
    func testWhatHappensWhenAGroupSuggestionBannerIsDismissed() {
        launchGroups()
        openPodcastFromLibrary("The Urbanist")
        openAddToGroup()
        element("addToGroup.row.Design & Architecture").tap()
        element("addToGroup.done").tap()
        XCTAssertTrue(element("podcast.groupSuggestion").waitForExistence(timeout: 5))

        element("podcast.groupSuggestion.dismiss").tap()
        XCTAssertTrue(element("podcast.groupSuggestion").waitForNonExistence(timeout: 5), "The banner should disappear")

        relaunchPreservingState()
        openPodcastFromLibrary("The Urbanist")
        XCTAssertTrue(app.buttons["podcast.more"].exists)
        XCTAssertFalse(element("podcast.groupSuggestion").exists, "A dismissed banner stays dismissed")
    }

    // MARK: Helpers

    @MainActor
    private func openAddToGroup(file: StaticString = #filePath, line: UInt = #line) {
        let more = app.buttons["podcast.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5), file: file, line: line)
        more.tap()
        let add = app.buttons["podcast.addToGroup"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Missing Add to Group…", file: file, line: line)
        add.tap()
        XCTAssertTrue(element("addToGroup.sheet").waitForExistence(timeout: 5), "Add to Group didn't open", file: file, line: line)
    }
}
