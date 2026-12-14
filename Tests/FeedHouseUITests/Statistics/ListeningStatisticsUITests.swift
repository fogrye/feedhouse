import XCTest

final class ListeningStatisticsUITests: FeedHouseUITestCase, @unchecked Sendable {
    private static let fixtureFlag = "--feedhouse-listening-statistics"

    @MainActor
    func testOverviewShowsTotalsChartAndPodcastsAndOpensAPodcastDetail() {
        app.launchArguments.append(Self.fixtureFlag)
        launch(scenario: "populated")
        openStatistics()

        let total = element("statistics.total")
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertFalse(total.label.hasPrefix("0 m"), total.label)
        for identifier in ["statistics.episodesCompleted", "statistics.longestDay", "statistics.streak",
                           "statistics.averageSession", "statistics.chart"] {
            XCTAssertTrue(element(identifier).exists, identifier)
        }

        let period = element("statistics.period")
        XCTAssertTrue(period.exists)
        for title in ["Month", "Year"] {
            period.buttons[title].tap()
            XCTAssertTrue(total.waitForExistence(timeout: 5), title)
            XCTAssertFalse(total.label.hasPrefix("0 m"), "\(title): \(total.label)")
        }
        period.buttons["Week"].tap()

        let next = element("statistics.next")
        let range = element("statistics.range")
        XCTAssertTrue(range.waitForExistence(timeout: 5))
        XCTAssertFalse(next.isEnabled)
        let currentRange = range.label
        element("statistics.previous").tap()
        XCTAssertNotEqual(range.label, currentRange)
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertFalse(total.label.hasPrefix("0 m"), total.label)
        XCTAssertTrue(next.isEnabled)
        next.tap()
        XCTAssertEqual(range.label, currentRange)

        let podcast = prefixed("statistics.podcast.", excluding: "statistics.podcasts.")
        scrollClearOfDock(podcast)
        XCTAssertTrue(podcast.exists)
        podcast.tap()

        XCTAssertTrue(element("statistics.detail.root").waitForExistence(timeout: 5))
        XCTAssertTrue(element("statistics.detail.header").exists)
        XCTAssertTrue(element("statistics.detail.averageSession").exists)
        XCTAssertTrue(element("statistics.detail.recentSession").exists)
        XCTAssertTrue(element("statistics.detail.range").exists)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("statistics.root").waitForExistence(timeout: 5))
    }

    @MainActor
    func testOverviewListsGroupsAndOpensAGroupDetail() {
        app.launchArguments.append(Self.fixtureFlag)
        launch(scenario: "groups")
        openStatistics()

        let header = element("statistics.groups.header")
        scrollClearOfDock(header)
        XCTAssertTrue(header.exists)
        let group = prefixed("statistics.group.")
        scrollClearOfDock(group)
        XCTAssertTrue(group.exists)
        group.tap()

        XCTAssertTrue(element("statistics.detail.root").waitForExistence(timeout: 5))
    }

    @MainActor
    func testEmptyLibraryShowsNoListeningYet() {
        launch(scenario: "emptyLibrary")
        openStatistics(expectingRoot: false)

        XCTAssertTrue(element("statistics.empty").waitForExistence(timeout: 5))
    }

    @MainActor
    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    /// The first element whose identifier starts with `prefix` (and not with `excluding`).
    @MainActor
    private func prefixed(_ prefix: String, excluding: String? = nil) -> XCUIElement {
        var format = "identifier BEGINSWITH %@"
        var arguments: [Any] = [prefix]
        if let excluding {
            format += " AND NOT (identifier BEGINSWITH %@)"
            arguments.append(excluding)
        }
        return app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: arguments)).firstMatch
    }

    /// Rows start under the floating dock or below the screen. Scrolls in quarter-screen drags (a swipe flings the
    /// list past short sections) until the element exists, is hittable and clears the dock.
    @MainActor
    private func scrollClearOfDock(_ target: XCUIElement) {
        let dock = prefixed("playback.dock.")
        let root = element("statistics.root")
        for _ in 0 ..< 12 {
            let clear = target.exists && target.isHittable && !(dock.exists && target.frame.maxY > dock.frame.minY)
            if clear { return }
            let start = root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let end = root.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            // The hold at the end stops any momentum, so each step moves a fixed distance.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
        }
    }

    @MainActor
    private func openStatistics(expectingRoot: Bool = true) {
        tab("Settings").tap()
        XCTAssertTrue(element("settings.root").waitForExistence(timeout: 5))
        let row = element("settings.statistics")
        for _ in 0 ..< 4 where !(row.exists && row.isHittable) {
            element("settings.root").swipeUp()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        if expectingRoot {
            XCTAssertTrue(element("statistics.root").waitForExistence(timeout: 5))
        }
    }
}
