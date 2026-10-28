import XCTest

final class GroupLibraryUITests: GroupsUITestCase, @unchecked Sendable {
    /// Home lists the groups with something to play, and a card's play button starts the group.
    @MainActor
    func testWhatHappensOnHomeWithGroupsThatHaveEpisodesToPlay() {
        launchGroups()
        selectTab("Home")

        step("Groups with a lineup get a card; the caught-up one doesn't") {
            XCTAssertTrue(app.staticTexts["Your Groups"].waitForExistence(timeout: 5))
            let techNews = element("home.group.Tech News")
            XCTAssertTrue(techNews.waitForExistence(timeout: 5))
            XCTAssertEqual(techNews.label, "Tech News, Next · The Vergecast")
            XCTAssertFalse(element("home.group.Sports").exists)
        }

        step("The play button plays the group's first episode from the group") {
            element("home.group.Tech News.play").tap()
            let mini = app.buttons["player.mini"]
            waitForLabel(mini, equalTo: "Bonus: hands-on with the new headset, The Vergecast · from Tech News")
            openUpNext()
            waitForSelection(chip("Tech News"), true)
            XCTAssertTrue(chip("Tech News").label.hasPrefix("Tech News, number 1 in plan"))
        }

        step("A card opens the group") {
            selectTab("Home")
            revealShelfCard("home.group.Interviews", in: "home.groups")
            element("home.group.Interviews").tap()
            XCTAssertTrue(detailSubtitle().waitForExistence(timeout: 5))
            XCTAssertTrue(app.navigationBars["Interviews"].exists)
        }
    }

    /// The Library shelf shows a card per group; See All lists them with pins that drive the Up Next bar.
    @MainActor
    func testWhatHappensWhenOpeningTheGroupsListFromTheLibrary() {
        launchGroups()
        openLibrary()

        step("The shelf shows group cards with their rules") {
            let techNews = element("library.group.Tech News")
            XCTAssertTrue(techNews.waitForExistence(timeout: 5))
            XCTAssertEqual(techNews.label, "Tech News, 3 podcasts · Newest first")
            XCTAssertTrue(element("library.group.Tech News.play").exists, "A group with a lineup can be played")
            XCTAssertTrue(element("library.podcasts.title").waitForExistence(timeout: 5))
        }

        step("See All lists every group in order") {
            element("library.groups.seeAll").tap()
            XCTAssertTrue(element("groups.list").waitForExistence(timeout: 5))
            let expected = [
                ("Tech News", "3 podcasts · Newest first"),
                ("Design & Architecture", "3 podcasts · Newest first"),
                ("Interviews", "2 podcasts · Oldest first"),
                ("Science", "1 podcast · Newest first"),
                ("Sports", "1 podcast · Newest first")
            ]
            var previousY: CGFloat = 0
            for (name, subtitle) in expected {
                let row = element("groups.row.\(name)")
                XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing the \(name) row")
                XCTAssertEqual(row.label, "\(name), \(subtitle)")
                XCTAssertGreaterThan(row.frame.minY, previousY, "\(name) is out of order")
                previousY = row.frame.minY
            }
            XCTAssertTrue(
                app.staticTexts["Order here is the order in the Groups sheet. A pin shows the group on the Up Next bar."]
                    .waitForExistence(timeout: 5)
            )
        }

        step("Pinning Science puts a chip on Up Next") {
            let pin = element("groups.row.Science.pin")
            XCTAssertEqual(pin.label, "Pin Science to Up Next")
            pin.tap()
            waitForLabel(pin, equalTo: "Unpin Science from Up Next")
            openUpNext()
            XCTAssertTrue(chip("Science").waitForExistence(timeout: 5))
            XCTAssertFalse(chip("Sports").exists, "Sports isn't pinned")
        }

        step("Edit switches to reordering and Done leaves it") {
            selectTab("Library")
            XCTAssertTrue(element("groups.list").waitForExistence(timeout: 5))
            element("groups.edit").tap()
            XCTAssertTrue(element("groups.done").waitForExistence(timeout: 5))
            XCTAssertTrue(
                app.staticTexts["Drag to reorder. Order here is the order in the Groups sheet. A pin shows the group on the Up Next bar."]
                    .waitForExistence(timeout: 5)
            )
            element("groups.done").tap()
            XCTAssertTrue(element("groups.edit").waitForExistence(timeout: 5))
        }

        step("A row opens its group") {
            element("groups.row.Interviews").tap()
            XCTAssertTrue(app.navigationBars["Interviews"].waitForExistence(timeout: 5))
            waitForLabel(detailSubtitle(), equalTo: "2 podcasts · Oldest first · One per podcast")
        }
    }

    /// New Group stays disabled until it has a name, counts the chosen podcasts and lands on the new group.
    @MainActor
    func testWhatHappensWhenANewGroupIsCreatedFromTheLibrary() {
        launchGroups()
        openLibrary()

        step("Library + → New Group opens an empty form") {
            element("library.add").tap()
            let newGroup = app.buttons["library.addGroup"]
            XCTAssertTrue(newGroup.waitForExistence(timeout: 5))
            newGroup.tap()
            XCTAssertTrue(element("newGroup.name").waitForExistence(timeout: 5))
            waitForLabel(element("newGroup.selectedCount"), equalTo: "Podcasts · 0 Selected")
        }

        step("Picks are counted, and Create stays disabled without a name") {
            let list = element("newGroup.list")
            for title in ["Hard Fork", "Decoder"] {
                let row = element("newGroup.podcast.\(title)")
                scroll(to: row, in: list)
                XCTAssertEqual(row.value as? String, "Not selected")
                row.tap()
                waitForValue(row, "Selected")
            }
            waitForLabel(element("newGroup.selectedCount"), equalTo: "Podcasts · 2 Selected")
            let create = element("newGroup.create")
            scrollToBottom(of: list, until: create)
            XCTAssertFalse(create.isEnabled, "Create needs a name")
        }

        step("Typing a name enables Create") {
            let list = element("newGroup.list")
            scrollToTop(of: list, until: element("newGroup.name"))
            typeText("Weekend Mix\n", into: element("newGroup.name"))
            let create = element("newGroup.create")
            scrollToBottom(of: list, until: create)
            XCTAssertTrue(create.isEnabled, "A named group can be created")
        }

        step("Create lands on the new group's detail") {
            element("newGroup.create").tap()
            XCTAssertTrue(app.navigationBars["Weekend Mix"].waitForExistence(timeout: 5))
            waitForLabel(detailSubtitle(), equalTo: "2 podcasts · Newest first · One per podcast")
            XCTAssertTrue(element("group.detail.podcast.Hard Fork").waitForExistence(timeout: 5))
            XCTAssertFalse(element("group.detail.podcast.The Vergecast").exists)
        }

        step("The Library shelf shows the new group") {
            goBack()
            XCTAssertTrue(element("library.filter").waitForExistence(timeout: 5))
            revealShelfCard("library.group.Weekend Mix", in: "library.groups")
            XCTAssertEqual(element("library.group.Weekend Mix").label, "Weekend Mix, 2 podcasts · Newest first")
        }
    }

    /// With no groups the Library suggests one from shared categories; Create Group opens New Group prefilled.
    @MainActor
    func testWhatHappensWhenALibrarySuggestionBecomesAGroup() {
        launchGroups("--feedhouse-groups-none")
        openLibrary()

        step("The shelf offers the suggestion and the New Group card") {
            let suggestion = element("library.groups.suggestion")
            XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
            XCTAssertEqual(suggestion.label, "Arts, Suggested · 2 podcasts")
            let newGroup = element("library.groups.new")
            XCTAssertTrue(newGroup.exists)
            XCTAssertEqual(newGroup.label, "New Group, Play podcasts together")
            XCTAssertFalse(element("library.groups.seeAll").exists, "There are no groups to see")
        }

        step("Create Group opens New Group with the suggestion's name and podcasts") {
            element("library.groups.suggestion").tap()
            let create = dialogButton("library.groups.suggestion.create", title: "Create Group")
            XCTAssertTrue(create.waitForExistence(timeout: 5))
            create.tap()
            let name = element("newGroup.name")
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.value as? String, "Arts")
            waitForLabel(element("newGroup.selectedCount"), equalTo: "Podcasts · 2 Selected")
            let list = element("newGroup.list")
            for title in ["99% Invisible", "Design Matters"] {
                let row = element("newGroup.podcast.\(title)")
                scroll(to: row, in: list)
                XCTAssertEqual(row.value as? String, "Selected", title)
            }
            let radiolab = element("newGroup.podcast.Radiolab")
            scrollToBottom(of: list, until: element("newGroup.create"))
            XCTAssertEqual(radiolab.value as? String, "Not selected")
            XCTAssertTrue(
                app.staticTexts[
                    "Suggested because these podcasts share the Arts category. Podcasts can belong to more than one group."
                ].waitForExistence(timeout: 5)
            )
        }

        step("Create makes the group") {
            let create = element("newGroup.create")
            XCTAssertTrue(isVisible(create, avoidingDock: true), "Create should still be in view")
            XCTAssertTrue(create.isEnabled, "A prefilled name can be created")
            create.tap()
            XCTAssertTrue(app.navigationBars["Arts"].waitForExistence(timeout: 5))
            waitForLabel(detailSubtitle(), equalTo: "2 podcasts · Newest first · One per podcast")
            goBack()
            XCTAssertTrue(element("library.group.Arts").waitForExistence(timeout: 5))
            XCTAssertTrue(element("library.groups.seeAll").exists)
        }
    }

    /// Not Interested removes the suggested card and offers the next category.
    @MainActor
    func testWhatHappensWhenALibrarySuggestionIsDismissed() {
        launchGroups("--feedhouse-groups-none")
        openLibrary()

        let suggestion = element("library.groups.suggestion")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(suggestion.label.contains("Arts"), suggestion.label)

        step("Not Interested removes the Arts suggestion") {
            suggestion.tap()
            let dismiss = dialogButton("library.groups.suggestion.dismiss", title: "Not Interested")
            XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
            dismiss.tap()
            waitUntil("The next category should replace Arts: \(suggestion.label)") {
                suggestion.exists && suggestion.label.contains("Society & Culture")
            }
            XCTAssertFalse(suggestion.label.contains("Arts"))
            XCTAssertTrue(element("library.groups.new").exists)
        }

        step("The dismissal survives a relaunch") {
            relaunchPreservingState()
            openLibrary()
            let again = element("library.groups.suggestion")
            XCTAssertTrue(again.waitForExistence(timeout: 5))
            XCTAssertTrue(again.label.contains("Society & Culture"), again.label)
        }
    }

    /// The Library filter narrows the podcast rows by group, Downloaded or Unplayed, and clearing shows them all.
    @MainActor
    func testWhatHappensWhenTheLibraryIsFilteredByGroupDownloadedOrUnplayed() {
        launchGroups()
        openLibrary()
        let everything = Set(Self.podcastTitles)
        let filter = element("library.filter")

        step("Unfiltered, the Library lists every podcast") {
            XCTAssertEqual(filter.value as? String, "Off")
            XCTAssertEqual(listedPodcastTitles(), everything)
        }

        step("Filtering by Tech News lists its three podcasts") {
            filter.tap()
            tapMenuChoice("Tech News")
            waitForValue(filter, "On")
            XCTAssertEqual(listedPodcastTitles(), ["The Vergecast", "Hard Fork", "Decoder"])
        }

        step("Choosing the group again clears the filter") {
            filter.tap()
            tapMenuChoice("Tech News")
            waitForValue(filter, "Off")
            XCTAssertEqual(listedPodcastTitles(), everything)
        }

        step("Unplayed lists the podcasts showing a new badge") {
            filter.tap()
            tapMenuChoice("Unplayed")
            waitForValue(filter, "On")
            // Longform was never listened to (no new count), Hard Fork's only new episode is the current one, and
            // The Rest Is Football is fully played. The set is compared without order: Library order follows dates.
            XCTAssertEqual(
                listedPodcastTitles(),
                ["Radiolab", "99% Invisible", "The Vergecast", "The Urbanist", "Decoder", "Design Matters"]
            )
        }

        step("Downloaded has nothing to show, and Show All Podcasts restores the list") {
            filter.tap()
            tapMenuChoice("Downloaded")
            XCTAssertTrue(app.staticTexts["No Downloaded Podcasts"].waitForExistence(timeout: 5))
            let clear = element("library.filter.clear")
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            clear.tap()
            waitForValue(filter, "Off")
            XCTAssertEqual(listedPodcastTitles(), everything)
        }
    }
}
