import XCTest

final class AddPodcastUITests: PodKnotUITestCase, @unchecked Sendable {
    @MainActor
    func testFindPodcastsInvitesNameOrRSSSearch() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()

        XCTAssertTrue(app.navigationBars["Find Podcasts"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["What would you like to hear?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Find a favorite show, or bring one in with its RSS feed link."].exists)
        XCTAssertTrue(app.staticTexts["Search by name. RSS links work too."].exists)
        XCTAssertTrue(app.searchFields["Podcast name or feed link"].isHittable)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Find Podcasts first visit"
        capture.lifetime = .keepAlways
        add(capture)
        app.navigationBars["Find Podcasts"].buttons["Library"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDirectorySearchShowsEpisodesAndWebsiteWithoutFeedSource() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Atlas\n")

        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Atlas Signals, PodKnot")
        let resultsCapture = XCTAttachment(screenshot: app.screenshot())
        resultsCapture.name = "Find Podcasts results"
        resultsCapture.lifetime = .keepAlways
        add(resultsCapture)
        result.tap()

        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["podcast.detail.title"].label, "Atlas Signals")
        XCTAssertTrue(app.staticTexts["Dispatches from the edge of the map."].exists)
        XCTAssertEqual(app.staticTexts["podcast.detail.categories"].label, "Technology · Arts")
        XCTAssertTrue(app.staticTexts["1 episode"].exists)
        XCTAssertTrue(app.staticTexts["Episodes"].exists)
        XCTAssertTrue(app.staticTexts["First Coordinates"].exists)
        XCTAssertFalse(app.staticTexts["Feed Source"].exists)
        XCTAssertFalse(app.links["podcast.preview.feedURL"].exists)
        let website = app.links["podcast.detail.website"]
        XCTAssertTrue(website.waitForExistence(timeout: 5))
        let preview = app.scrollViews.firstMatch
        for _ in 0 ..< 3 where !website.isHittable {
            preview.swipeUp()
        }
        XCTAssertTrue(website.isHittable)
        XCTAssertTrue(app.buttons["podcast.follow"].isEnabled)
        let previewCapture = XCTAttachment(screenshot: app.screenshot())
        previewCapture.name = "Unfollowed podcast with episodes"
        previewCapture.lifetime = .keepAlways
        add(previewCapture)
        let episode = app.descendants(matching: .any)["podcast.preview.episode"]
        XCTAssertTrue(episode.isHittable)
        episode.tap()
        XCTAssertEqual(app.staticTexts["episode.detail.title"].label, "First Coordinates")
        XCTAssertTrue(app.staticTexts["Episode notes about finding our bearings."].exists)
        XCTAssertTrue(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertTrue(app.buttons["Show more"].exists)
        XCTAssertTrue(app.staticTexts["episode.noChapters"].exists)
        XCTAssertFalse(app.buttons["episode.play"].exists)
        let episodeCapture = XCTAttachment(screenshot: app.screenshot())
        episodeCapture.name = "Unfollowed episode information"
        episodeCapture.lifetime = .keepAlways
        add(episodeCapture)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["podcast.follow"].waitForExistence(timeout: 5))

        XCTAssertFalse(app.buttons["podcast.preview.more"].exists)
        XCTAssertFalse(app.staticTexts["About This Podcast"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    @MainActor
    func testFollowingPreviewOpensDetailAndBackRetainsQuery() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let follow = app.buttons["podcast.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    @MainActor
    func testRSSSearchShowsResultBeforeOpeningPreview() {
        launch(scenario: "directorySearch")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        search.typeText("https://fixtures.podknot.example/atlas.xml\n")
        XCTAssertTrue(app.staticTexts["Podcast from RSS Feed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        let result = app.buttons["rss.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Episodes"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, "https://fixtures.podknot.example/atlas.xml")
    }

    @MainActor
    func testNoResultsOffersChangeSearch() {
        launch(scenario: "searchNoResults")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        search.typeText("Nothing\n")
        XCTAssertTrue(app.staticTexts["No Podcasts Found"].waitForExistence(timeout: 5))
        app.buttons["Change Search"].tap()
        // Changing the search keeps the field focused and empty, ready for a new query.
        XCTAssertFalse(app.staticTexts["No Podcasts Found"].waitForExistence(timeout: 1))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["What would you like to hear?"].exists)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["What would you like to hear?"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDirectoryFailurePreservesQueryAcrossRetry() {
        launch(scenario: "directoryFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        search.typeText("Unavailable\n")
        let failure = app.staticTexts["The directory returned HTTP 503. Try again shortly."]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Unavailable")
        app.buttons["Try Again"].tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Unavailable")
    }

    @MainActor
    func testRSSConnectionFailurePreservesEnteredLinkAcrossRetry() {
        launch(scenario: "rssFailure")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let link = "https://fixtures.podknot.example/unavailable.xml"
        search.tap()
        search.typeText("\(link)\n")
        let failure = app.staticTexts["The feed returned HTTP 503. Check the address and try again."]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, link)
        app.buttons["Try Again"].tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, link)
    }

    @MainActor
    func testAlreadyFollowingDirectoryResultOpensDetail() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    @MainActor
    func testAlreadyFollowingRSSAliasShowsResultThenOpensDetail() {
        launch(scenario: "alreadyFollowing")
        tab("Library").tap()
        app.buttons["library.addPodcast"].tap()
        let search = app.searchFields["Podcast name or feed link"]
        search.tap()
        let link = "https://fixtures.podknot.example/atlas-alias.xml"
        search.typeText("\(link)\n")
        let result = app.buttons["rss.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["podcast.detail.title"].exists)
        result.tap()
        XCTAssertTrue(app.staticTexts["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, link)
    }
}
