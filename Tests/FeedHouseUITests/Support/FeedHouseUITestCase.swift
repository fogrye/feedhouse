import XCTest

class FeedHouseUITestCase: XCTestCase, @unchecked Sendable {
    @MainActor
    let app = XCUIApplication()

    @MainActor
    private var fixtureScenario: String?
    @MainActor
    private var journeySteps: [String] = []

    @MainActor
    func launch(
        scenario: String,
        resetState: Bool = true,
        environment: [String: String] = [:]
    ) {
        fixtureScenario = scenario
        app.terminate()
        app.launchEnvironment = [
            "FEEDHOUSE_UI_TESTING": "1",
            "FEEDHOUSE_SCENARIO": scenario,
            // Animations only slow the idle waits; tests that assert on timing pass "1" in `environment`.
            "FEEDHOUSE_ANIMATION_SPEED": "10",
            // Xcode launches the app with OS_ACTIVITY_DT_MODE=YES, which copies every os_log line to its console
            // synchronously on the calling thread. XCTest answers each element query inside the app, on the main
            // thread, and logs every accessibility attribute it reads: about 10 MB of console text in the first half
            // minute of a Groups journey, and 40% of the main thread's CPU time (a Time Profiler trace of the whole
            // test). "NO" makes Xcode leave the variable out; the logs still reach the unified log.
            "OS_ACTIVITY_DT_MODE": "NO"
        ]
        app.launchEnvironment.merge(environment) { _, new in new }
        if resetState {
            app.launchEnvironment["FEEDHOUSE_RESET_STATE"] = "1"
        }
        app.launch()
    }

    @MainActor
    func relaunchPreservingState() {
        XCTAssertNotNil(fixtureScenario, "A fixture scenario must be launched first")
        guard fixtureScenario != nil else { return }
        var environment = app.launchEnvironment
        environment.removeValue(forKey: "FEEDHOUSE_RESET_STATE")
        app.terminate()
        app.launchEnvironment = environment
        app.launch()
    }

    @MainActor
    func step(_ name: String, _ body: () -> Void) {
        journeySteps.append(name)
        XCTContext.runActivity(named: name) { _ in body() }
    }

    enum QueueSurface {
        case upNext
        case expandedPlayer
    }

    @MainActor
    func assertQueue(
        _ episodeGUIDs: [String],
        on surface: QueueSurface,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        showQueue(on: surface, file: file, line: line)

        let matches: () -> Bool = { [self] in
            let lists = queueLists(on: surface)
            if episodeGUIDs.isEmpty {
                let empty = app.descendants(matching: .any)["queue.empty"]
                return empty.exists && lists.allSatisfy { queueRows(in: $0).isEmpty }
            }
            guard lists.count == 1 else { return false }
            let rows = queueRows(in: lists[0])
            let uniqueIDs = Set(rows.map(\.identifier))
            guard uniqueIDs.count == episodeGUIDs.count else { return false }
            return episodeGUIDs.enumerated().allSatisfy { index, guid in
                let matching = rows.filter { $0.identifier.hasSuffix(":\(guid)") }
                return !matching.isEmpty &&
                    matching.allSatisfy {
                        $0.value as? String == "Position \(index + 1) of \(episodeGUIDs.count)"
                    }
            }
        }
        let predicate = NSPredicate { _, _ in matches() }
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: 5
        )
        XCTAssertEqual(
            result, .completed,
            "Expected queue \(episodeGUIDs); hierarchy: \(app.debugDescription)",
            file: file, line: line
        )
    }

    @MainActor
    private func queueLists(on surface: QueueSurface) -> [XCUIElement] {
        let expanded = app.descendants(matching: .any)["player.queue.expanded"]
        let bounds = expanded.exists ? expanded.frame : .zero
        return app.descendants(matching: .any).matching(identifier: "queue.list")
            .allElementsBoundByIndex.filter { list in
                switch surface {
                case .upNext:
                    return !expanded.exists
                case .expandedPlayer:
                    return expanded.exists && bounds.contains(list.frame)
                }
            }
    }

    @MainActor
    private func queueRows(in list: XCUIElement) -> [XCUIElement] {
        list.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "queue.row.")
        ).allElementsBoundByIndex.filter { row in
            let frame = row.frame
            return frame.width > 0 && frame.height > 0 && frame.intersects(list.frame)
        }
    }

    @MainActor
    func queueRow(
        _ guid: String, on surface: QueueSurface,
        file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let lists = queueLists(on: surface).filter { !queueRows(in: $0).isEmpty }
        XCTAssertEqual(lists.count, 1, "Expected one visible queue list", file: file, line: line)
        let candidates = lists.first.map { queueRows(in: $0) } ?? []
        let matching = candidates.filter { $0.identifier.hasSuffix(":\(guid)") && $0.elementType != .image }
        XCTAssertEqual(matching.count, 1, "Expected one row for \(guid)", file: file, line: line)
        return matching.first ?? app.descendants(matching: .any)["missing.queue.row.\(guid)"]
    }

    @MainActor
    private func showQueue(on surface: QueueSurface, file: StaticString, line: UInt) {
        switch surface {
        case .upNext:
            if app.descendants(matching: .any)["player.queue.expanded"].exists {
                let close = app.buttons["Minimize player"]
                XCTAssertTrue(close.waitForExistence(timeout: 5), file: file, line: line)
                close.tap()
            }
            let upNext = tab("Up Next")
            XCTAssertTrue(upNext.waitForExistence(timeout: 5), file: file, line: line)
            XCTAssertTrue(upNext.isHittable, file: file, line: line)
            upNext.tap()
            XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5), file: file, line: line)
        case .expandedPlayer:
            if !app.descendants(matching: .any)["player.queue.expanded"].exists {
                let mini = app.buttons["player.mini"]
                XCTAssertTrue(mini.waitForExistence(timeout: 5), file: file, line: line)
                XCTAssertTrue(mini.isHittable, file: file, line: line)
                mini.tap()
                let queue = app.buttons["player.queue"]
                XCTAssertTrue(queue.waitForExistence(timeout: 5), file: file, line: line)
                XCTAssertTrue(queue.isHittable, file: file, line: line)
                queue.tap()
            }
            let expanded = app.descendants(matching: .any)["player.queue.expanded"]
            XCTAssertTrue(expanded.waitForExistence(timeout: 5), file: file, line: line)
        }
    }

    @MainActor
    func assertCurrentEpisode(title: String, paused: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let mini = app.buttons["player.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertFalse(app.descendants(matching: .any)["player.queue.expanded"].exists, file: file, line: line)
        let label = NSPredicate(format: "label == %@", "\(title), Atlas Signals")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: label, object: mini)], timeout: 5),
            .completed, file: file, line: line
        )
        let control = app.buttons["player.mini.playPause"]
        XCTAssertTrue(control.waitForExistence(timeout: 5), file: file, line: line)
        let transport = NSPredicate(format: "label == %@", paused ? "Play" : "Pause")
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: transport, object: control)], timeout: 5),
            .completed, file: file, line: line
        )
    }

    @MainActor
    func typeText(_ text: String, into field: XCUIElement) {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        field.tap()
        let first = XCTNSPredicateExpectation(predicate: focused, object: field)
        if XCTWaiter.wait(for: [first], timeout: 1) != .completed {
            field.tap()
        }
        XCTAssertEqual(
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 3),
            .completed
        )
        field.typeText(text)
    }

    @MainActor
    func tab(_ visibleLabel: String) -> XCUIElement {
        let identifier: String
        switch visibleLabel {
        case "Home": identifier = "dock.tab.home"
        case "Library": identifier = "dock.tab.library"
        case "Up Next": identifier = "dock.tab.upNext"
        case "Settings": identifier = "dock.tab.settings"
        default:
            XCTFail("Unknown playback dock tab: \(visibleLabel)")
            return app.buttons["missing.dock.tab"]
        }
        return app.buttons[identifier]
    }

    /// Opens the fixture podcast from the Library root; reselecting the tab pops any pushed pages first.
    @MainActor
    func openLibraryPodcast(_ name: String = "Atlas Signals, FeedHouse") {
        let library = tab("Library")
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        library.tap()
        let podcast = app.descendants(matching: .any)[name]
        if !podcast.waitForExistence(timeout: 2) {
            library.tap()
        }
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        podcast.tap()
    }

    /// Home lists only continue-listening and new releases; the Library always reaches every fixture episode.
    @MainActor
    func openLibraryEpisode(named title: String) {
        openLibraryPodcast()
        let episode = app.buttons[title]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.staticTexts["episode.detail.title"].waitForExistence(timeout: 5))
    }

    @MainActor
    @discardableResult
    func openPlayer() -> XCUIElement {
        let miniPlayer = app.buttons["player.mini"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.isHittable)
        miniPlayer.tap()
        let player = app.descendants(matching: .any)["player.nowPlaying"]
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        return player
    }

    @MainActor
    func minimizePlayer() {
        let minimize = app.buttons["Minimize player"]
        XCTAssertTrue(minimize.waitForExistence(timeout: 5))
        XCTAssertTrue(minimize.isHittable)
        minimize.tap()
        XCTAssertTrue(app.buttons["player.mini"].waitForExistence(timeout: 5))
    }

    /// Scrolls `scrollable` until `control` is hittable; fixture screens need at most a few swipes.
    @MainActor
    func reveal(_ control: XCUIElement, in scrollable: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(control.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0 ..< 3 where !control.isHittable {
            scrollable.swipeUp()
        }
        XCTAssertTrue(control.isHittable, file: file, line: line)
    }

    /// An open queue or chapter panel slides the episode description (and the chapter heading) under the
    /// controls, where they can't be tapped.
    @MainActor
    func assertFooterHiddenBehindPanel(
        includingChapterHeading: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) {
        var hidden = [app.buttons["player.description"]]
        if includingChapterHeading { hidden.append(app.buttons["player.chapters"]) }
        for element in hidden {
            XCTAssertFalse(element.exists && element.isHittable, "\(element) is visible behind the panel", file: file, line: line)
        }
        // They should also be out of the accessibility tree; since ce837ee VoiceOver can still reach them.
        // Strict: once the app hides them again this expected failure fails and should be removed.
        XCTExpectFailure("ce837ee keeps the player footer in the accessibility tree behind panels") {
            for element in hidden {
                XCTAssertFalse(element.exists, "\(element) is exposed to accessibility behind the panel", file: file, line: line)
            }
        }
    }

    /// A queue row whose label starts with the episode title.
    @MainActor
    func queueEpisode(named title: String, in queue: XCUIElement) -> XCUIElement {
        queue.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", title))
            .firstMatch
    }

    @MainActor
    func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Downloads opens from Library's shortcuts, above the podcast list.
    @MainActor
    func openDownloadsFromLibrary() {
        tab("Library").tap()
        let downloads = app.buttons["library.downloads"]
        XCTAssertTrue(downloads.waitForExistence(timeout: 5))
        downloads.tap()
        XCTAssertTrue(app.descendants(matching: .any)["downloads.list"].waitForExistence(timeout: 5))
    }

    /// A Downloads row subtitle, matched by its leading status or podcast ("Waiting for space · 52 MB").
    @MainActor
    func downloadStatus(_ prefix: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    /// A downloaded fixture row reads "Atlas Signals · <size>".
    @MainActor
    var availableOfflineStatus: XCUIElement { downloadStatus("Atlas Signals · ") }

    override func tearDown() {
        MainActor.assumeIsolated { attachFailureContext() }
        super.tearDown()
    }

    @MainActor
    private func attachFailureContext() {
        if let run = testRun, run.failureCount > 0 {
            let context = """
                Scenario: \(fixtureScenario ?? "none")
                Arguments: \(app.launchArguments)
                Steps: \(journeySteps.joined(separator: " → "))
                State: \(app.state.rawValue)
                """
            let details = XCTAttachment(string: context)
            details.name = "Journey failure context"
            add(details)
            if app.state == .runningForeground {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Failure screenshot"
                add(screenshot)
                let hierarchy = XCTAttachment(string: app.debugDescription)
                hierarchy.name = "Failure hierarchy"
                add(hierarchy)
            }
        }
    }
}
