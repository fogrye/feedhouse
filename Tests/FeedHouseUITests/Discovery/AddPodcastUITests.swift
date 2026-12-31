import XCTest

final class AddPodcastUITests: FeedHouseUITestCase, @unchecked Sendable {
    @MainActor
    func testFindPodcastsInvitesNameOrRSSSearch() {
        launch(scenario: "directorySearch")
        let search = openFindPodcasts()
        XCTAssertTrue(app.navigationBars["Find Podcasts"].exists)
        XCTAssertTrue(app.staticTexts["What would you like to hear?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Find a favorite show, or bring one in with its RSS feed link."].exists)
        XCTAssertTrue(app.staticTexts["Search by name. RSS links work too."].exists)
        XCTAssertTrue(search.isHittable)
        attachScreenshot(named: "Find Podcasts first visit")
        app.navigationBars["Find Podcasts"].buttons["Library"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSourcesHaveTheirOwnSectionsAndKnowPastedLinks() {
        app.launchArguments = ["--feedhouse-search-sources"]
        launch(scenario: "directorySearch")
        let search = openFindPodcasts(prompt: "Podcast name or link")
        XCTAssertTrue(app.staticTexts["Search by name. RSS, Video Channels, and Archive links work too."].exists)
        search.tap()
        search.typeText("Atlas\n")

        let result = app.buttons["source.video.result.harbour"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["directory.result.atlas"].exists)
        XCTAssertTrue(app.staticTexts["search.source.video"].exists)
        XCTAssertTrue(app.staticTexts["Archive isn’t available right now."].exists)
        attachScreenshot(named: "Search with sources")
        result.tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.buttons.firstMatch.tap()
        search.typeText("https://fixtures.feedhouse.example/page\n")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["directory.result.atlas"].exists)
        attachScreenshot(named: "Pasted link a source knows")
    }

    @MainActor
    func testDirectorySearchShowsEpisodesAndWebsiteWithoutFeedSource() {
        launch(scenario: "directorySearch")
        let search = openFindPodcasts()
        search.tap()
        search.typeText("Atlas\n")

        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertEqual(result.label, "Atlas Signals, FeedHouse")
        attachScreenshot(named: "Find Podcasts results")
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
        // iOS exposes SwiftUI's Link as a button, so match the website link by identifier alone.
        let website = app.descendants(matching: .any)["podcast.detail.website"]
        reveal(website, in: app.scrollViews.firstMatch)
        XCTAssertTrue(app.buttons["podcast.follow"].isEnabled)
        attachScreenshot(named: "Unfollowed podcast with episodes")
        let episode = app.descendants(matching: .any)["podcast.preview.episode"]
        XCTAssertTrue(episode.isHittable)
        episode.tap()
        XCTAssertEqual(app.staticTexts["episode.detail.title"].label, "First Coordinates")
        XCTAssertTrue(app.staticTexts["Episode notes about finding our bearings."].exists)
        XCTAssertTrue(app.staticTexts["ABOUT THIS EPISODE"].exists)
        XCTAssertTrue(app.buttons["Show more"].exists)
        XCTAssertTrue(app.staticTexts["episode.noChapters"].exists)
        XCTAssertFalse(app.buttons["episode.play"].exists)
        attachScreenshot(named: "Unfollowed episode information")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["podcast.follow"].waitForExistence(timeout: 5))

        XCTAssertFalse(app.buttons["podcast.preview.more"].exists)
        XCTAssertFalse(app.staticTexts["About This Podcast"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    /// An episode of a podcast that isn't followed plays from its row, and the podcast stays unfollowed.
    @MainActor
    func testUnfollowedPodcastsEpisodePlaysWithoutFollowing() {
        launch(scenario: "directorySearch")
        let search = openFindPodcasts()
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()

        let play = app.buttons["podcast.preview.episode.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertEqual(play.label, "Play First Coordinates")
        play.tap()

        XCTAssertTrue(app.buttons["player.mini"].wait(
            for: \.label, toEqual: "First Coordinates, Atlas Signals", timeout: 5
        ))
        XCTAssertTrue(play.wait(for: \.label, toEqual: "Pause First Coordinates", timeout: 5))
        XCTAssertTrue(app.buttons["podcast.follow"].exists, "Playing doesn't follow the podcast")
        attachScreenshot(named: "Unfollowed episode playing")
    }

    @MainActor
    func testFollowingPreviewOpensDetailAndBackRetainsQuery() {
        launch(scenario: "directorySearch")
        let search = openFindPodcasts()
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        let follow = app.buttons["podcast.follow"]
        XCTAssertTrue(follow.waitForExistence(timeout: 5))
        follow.tap()
        XCTAssertTrue(app.buttons["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertTrue(app.staticTexts["Podcasts"].waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    @MainActor
    func testRSSSearchShowsResultBeforeOpeningPreview() {
        launch(scenario: "directorySearch")
        let search = openFindPodcasts()
        search.tap()
        search.typeText("https://fixtures.feedhouse.example/atlas.xml\n")
        XCTAssertTrue(app.staticTexts["Podcast from RSS Feed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        let result = app.buttons["rss.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.descendants(matching: .any)["podcast.preview"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Episodes"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, "https://fixtures.feedhouse.example/atlas.xml")
    }

    @MainActor
    func testNoResultsOffersChangeSearch() {
        launch(scenario: "searchNoResults")
        let search = openFindPodcasts()
        search.tap()
        search.typeText("Nothing\n")
        XCTAssertTrue(app.staticTexts["No Podcasts Found"].waitForExistence(timeout: 5))
        app.buttons["Change Search"].tap()
        // Changing the search clears the result and the field, ready for a new query.
        XCTAssertTrue(app.staticTexts["No Podcasts Found"].waitForNonExistence(timeout: 5))
        XCTAssertNotEqual(search.value as? String, "Nothing")
        XCTAssertFalse(app.staticTexts["What would you like to hear?"].exists)
    }

    @MainActor
    func testDirectoryFailurePreservesQueryAcrossRetry() {
        launch(scenario: "directoryFailure")
        let search = openFindPodcasts()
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
        let search = openFindPodcasts()
        let link = "https://fixtures.feedhouse.example/unavailable.xml"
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
        let search = openFindPodcasts()
        search.tap()
        search.typeText("Atlas\n")
        let result = app.buttons["directory.result.atlas"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.buttons["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, "Atlas")
    }

    @MainActor
    func testAlreadyFollowingRSSAliasShowsResultThenOpensDetail() {
        launch(scenario: "alreadyFollowing")
        let search = openFindPodcasts()
        search.tap()
        let link = "https://fixtures.feedhouse.example/atlas-alias.xml"
        search.typeText("\(link)\n")
        let result = app.buttons["rss.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["podcast.detail.title"].exists)
        result.tap()
        XCTAssertTrue(app.buttons["podcast.detail.following"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["podcast.preview"].exists)
        app.navigationBars.buttons["Find Podcasts"].tap()
        XCTAssertEqual(search.value as? String, link)
    }

    @MainActor
    private func openFindPodcasts(prompt: String = "Podcast name or feed link") -> XCUIElement {
        let library = tab("Library")
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        // A library with podcasts adds through the "+" menu; an empty one shows Add Podcast in its empty state.
        let addMenu = app.buttons["library.add"]
        if addMenu.waitForExistence(timeout: 2) { addMenu.tap() }
        let add = app.buttons["library.addPodcast"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let search = app.searchFields[prompt]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        return search
    }
}
