import XCTest

final class AddPodcastUITests: PodKnotUITestCase {
    @MainActor
    func testEntryExplainsBothAddMethods() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        XCTAssertTrue(app.navigationBars["Add Podcast"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Cancel"].isHittable)

        XCTAssertTrue(app.staticTexts["Find a podcast by name"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Search the podcast directory, then preview a show before following it."].exists)

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)

        let addByRSS = app.buttons["Add by RSS Link"]
        XCTAssertTrue(addByRSS.waitForExistence(timeout: 5))
        addByRSS.tap()

        XCTAssertTrue(app.staticTexts["RSS FEED URL"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Paste a podcast’s RSS feed link. Preview it before following it."].exists)
        XCTAssertTrue(app.textFields["rss.address"].exists)
        XCTAssertTrue(app.buttons["Paste Link"].exists)
        XCTAssertTrue(app.staticTexts["Use the RSS feed link, not a website or an Apple Podcasts page."].exists)
        XCTAssertTrue(app.staticTexts["Where do I find the link?"].exists)
        XCTAssertTrue(app.staticTexts["Your podcast host lists the feed link in your show settings."].exists)
        XCTAssertTrue(app.buttons["Search by Name"].isHittable)
    }

    @MainActor
    func testRSSPreviewStartsDisabledUntilAnAddressIsEntered() {
        launch(scenario: "rssFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        app.buttons["Add by RSS Link"].tap()

        let preview = app.buttons["rss.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "Preview RSS podcast")
        XCTAssertFalse(preview.isEnabled)
    }

    @MainActor
    func testDirectorySearchShowsResultCountAndPreviewDetails() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Atlas\n")

        XCTAssertTrue(app.staticTexts["Results (1)"].waitForExistence(timeout: 5))
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Atlas Signals, PodKnot")
        result.tap()

        let preview = app.descendants(matching: .any)["podcast.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Atlas Signals"].exists)
        XCTAssertTrue(app.staticTexts["PodKnot"].exists)
        XCTAssertTrue(app.staticTexts["About"].exists)
        XCTAssertTrue(app.staticTexts["Dispatches from the edge of the map."].exists)
        XCTAssertTrue(app.staticTexts["Feed Source"].exists)
        XCTAssertTrue(app.staticTexts["https://fixtures.podknot.example/atlas.xml"].exists)
        XCTAssertTrue(app.staticTexts["1 Episode"].exists)
        let follow = app.buttons["podcast.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        XCTAssertTrue(follow.isEnabled)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Podcast preview"
        capture.lifetime = .keepAlways
        add(capture)
        preview.swipeUp()
        XCTAssertTrue(follow.isHittable)
    }

    @MainActor
    func testNoResultsOffersChangeSearch() {
        launch(scenario: "searchNoResults")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Nothing\n")

        XCTAssertTrue(app.staticTexts["No Podcasts Found"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Try a different search."].exists)
        let changeSearch = app.buttons["Change Search"]
        XCTAssertTrue(changeSearch.isHittable)
        changeSearch.tap()
        XCTAssertTrue(app.staticTexts["Find a podcast by name"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDirectoryFailurePreservesQueryAcrossRetry() {
        launch(scenario: "directoryFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let query = "Unavailable"
        search.tap()
        search.typeText("\(query)\n")

        let failure = app.staticTexts["The directory returned HTTP 503. Try again shortly."]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, query)

        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, query)
    }

    @MainActor
    func testInvalidRSSAddressRemainsVisibleWithItsValidationMessage() {
        launch(scenario: "rssFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        app.buttons["Add by RSS Link"].tap()

        let address = app.textFields["rss.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        let invalidAddress = "not a feed"
        address.tap()
        address.typeText(invalidAddress)

        let preview = app.buttons["rss.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.isEnabled)
        preview.tap()

        let validation = app.staticTexts["Enter a valid HTTP or HTTPS RSS address."]
        XCTAssertTrue(validation.waitForExistence(timeout: 5))
        XCTAssertFalse(preview.isEnabled)
        XCTAssertEqual(address.value as? String, invalidAddress)
    }

    @MainActor
    func testRSSConnectionFailurePreservesEnteredAddressAcrossRetry() {
        launch(scenario: "rssFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        app.buttons["Add by RSS Link"].tap()

        let address = app.textFields["rss.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        let enteredAddress = "https://fixtures.podknot.example/unavailable.xml"
        address.tap()
        address.typeText(enteredAddress)
        app.buttons["rss.preview"].tap()

        let failure = app.staticTexts["The feed returned HTTP 503. Check the address and try again."]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, enteredAddress)

        let retry = app.buttons["Try Again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(address.value as? String, enteredAddress)
    }

    @MainActor
    func testAlreadyFollowingOpensPodcastDetailWithoutPreview() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        let search = app.searchFields["Podcast name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()

        let detail = app.staticTexts["podcast.detail.title"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertEqual(detail.label, "Atlas Signals")
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
    }

    @MainActor
    func testAlreadyFollowingRSSLinkOpensPodcastDetail() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        app.buttons["Add by RSS Link"].tap()

        let address = app.textFields["rss.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("https://fixtures.podknot.example/atlas.xml")
        app.buttons["rss.preview"].tap()

        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
    }

    @MainActor
    func testAlreadyFollowingRedirectedRSSLinkOpensPodcastDetail() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        app.buttons["Add by RSS Link"].tap()

        let address = app.textFields["rss.address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText("https://fixtures.podknot.example/atlas-alias.xml")
        app.buttons["rss.preview"].tap()

        XCTAssertTrue(app.staticTexts["podcast.detail.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
    }
}
