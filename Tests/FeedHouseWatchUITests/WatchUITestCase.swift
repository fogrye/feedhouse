import XCTest

/// Shared launch and query helpers for the Watch journeys. Each subclass covers one area so it can be
/// run on its own with `-only-testing:FeedHouseWatchUITests/<Class>`.
class WatchUITestCase: XCTestCase, @unchecked Sendable {
    @MainActor let app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// Launches a fixture. Without `reset` the durable test store keeps downloads and checkpoints.
    @MainActor
    func launch(scenario: String = "library", reset: Bool = true, flags: [String] = [],
                expectsSession: Bool = true) {
        app.launchArguments = ["--watch-ui-testing", "--watch-fixture", scenario] + flags
        if reset { app.launchArguments.append("--watch-reset") }
        app.launch()
        let ready = expectsSession ? app.buttons["watch.nowPlaying"] : app.buttons["watch.library"]
        XCTAssertTrue(ready.waitForExistence(timeout: 25), app.debugDescription)
    }

    @MainActor
    func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.buttons.matching(identifier: id).firstMatch
        scrollTo(element, file: file, line: line)
        XCTAssertTrue(element.isEnabled, "Disabled \(id)", file: file, line: line)
        element.tap()
    }

    /// Screens are short, non-lazy scroll views: the element exists once the screen loads and at most a
    /// few swipes bring it on screen. A row scrolled partly under the navigation bar counts as off screen: a tap
    /// there lands on Back.
    @MainActor
    func scrollTo(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing \(element): \(app.debugDescription)",
                      file: file, line: line)
        let header = app.navigationBars.firstMatch
        func underHeader() -> Bool {
            guard header.exists, !header.buttons[element.identifier].exists else { return false }
            return element.frame.minY < header.frame.maxY
        }
        for _ in 0..<3 where !element.isHittable || underHeader() {
            if element.frame.maxY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
    }

    @MainActor
    func assertPlaying(_ playing: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.buttons["watch.player.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 15), file: file, line: line)
        wait(for: toggle, "value == %@", playing ? "Playing" : "Paused", timeout: 10, file: file, line: line)
    }

    @MainActor
    func assertLabel(_ id: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: app.buttons[id], "label == %@", label, timeout: 10, file: file, line: line)
    }

    @MainActor
    var progress: XCUIElement { app.descendants(matching: .any)["watch.player.progress"] }

    /// Current playback position in seconds, read from the progress ring's accessibility value.
    @MainActor
    func elapsed(file: StaticString = #filePath, line: UInt = #line) -> Double {
        XCTAssertTrue(progress.waitForExistence(timeout: 10), file: file, line: line)
        let value = Double(progress.value as? String ?? "")
        XCTAssertNotNil(value, "Unreadable progress value", file: file, line: line)
        return value ?? 0
    }

    @MainActor
    func waitForElapsed(atLeast seconds: Double, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: progress, "value != nil AND value.doubleValue >= %f", seconds, timeout: 12, file: file, line: line)
    }

    @MainActor
    func waitForElapsed(below seconds: Double, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: progress, "value != nil AND value.doubleValue < %f", seconds, timeout: 8, file: file, line: line)
    }

    @MainActor
    func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func wait(for element: XCUIElement, _ format: String, _ argument: CVarArg, timeout: TimeInterval,
                      file: StaticString, line: UInt) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argument), object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        XCTAssertEqual(result, .completed, "\(element) never matched \(format) with \(argument)", file: file, line: line)
    }
}
