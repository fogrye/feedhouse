import XCTest

/// Polls `condition`, first at once and then every `interval` seconds, until it holds or `timeout` passes. XCTest's
/// own waits (`waitForExistence`, `XCTNSPredicateExpectation`) look for the first time only after a full second, so
/// each of the several hundred in a run cost a second even for an element already on screen.
func poll(timeout: TimeInterval, interval: TimeInterval = 0.2, until condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: timeout)
    while !condition() {
        guard Date() < deadline else { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: interval))
    }
    return true
}

extension XCUIElement {
    /// `waitForExistence` without the one-second floor.
    @MainActor
    func appears(within timeout: TimeInterval) -> Bool {
        poll(timeout: timeout) { exists }
    }

    /// `waitForNonExistence` without the one-second floor.
    @MainActor
    func disappears(within timeout: TimeInterval) -> Bool {
        poll(timeout: timeout) { !exists }
    }

    /// Whether the element matches `format` (`NSPredicate` syntax; `arguments` fill its placeholders) within
    /// `timeout`. A missing element isn't read: that would fail the test instead of waiting for it.
    @MainActor
    func satisfies(_ format: String, _ arguments: CVarArg..., within timeout: TimeInterval) -> Bool {
        let predicate = withVaList(arguments) { NSPredicate(format: format, arguments: $0) }
        return poll(timeout: timeout) { exists && predicate.evaluate(with: self) }
    }

    /// `isHittable` that answers false, not a test failure, while the element has no hit point: a control whose
    /// screen is laying out reports "Activation point invalid" as an issue, and such a control is simply not
    /// tappable yet.
    @MainActor
    var isHittableNow: Bool {
        var hittable = false
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("A control that is laying out has no hit point", options: options) {
            hittable = isHittable
        }
        return hittable
    }
}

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
        let ready = app.buttons.matching(identifier: expectsSession ? "watch.nowPlaying" : "watch.library").firstMatch
        XCTAssertTrue(ready.appears(within: 25), app.debugDescription)
        // The first screen is still animating in for a moment after it exists; a tap before it takes hold is lost.
        _ = poll(timeout: 3) { ready.isHittableNow }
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
        XCTAssertTrue(element.appears(within: 10), "Missing \(element): \(app.debugDescription)",
                      file: file, line: line)
        let header = app.navigationBars.firstMatch
        // Back and Now Playing sit in the navigation bar and never scroll, and XCTest often doesn't count the glass
        // buttons in the corners as hittable though they take taps. While the bar lays out they have an empty frame
        // for a moment (`isHittable` would fail the test then), so they only wait for a frame on screen.
        if header.buttons[element.identifier].exists {
            let onScreen = poll(timeout: 5) { !element.frame.isEmpty && app.frame.intersects(element.frame) }
            XCTAssertTrue(onScreen, "\(element) has no frame on screen: \(element.frame)", file: file, line: line)
            return
        }
        func underHeader() -> Bool {
            header.exists && element.frame.minY < header.frame.maxY
        }
        for _ in 0..<3 {
            guard !element.isHittableNow || underHeader() else { return }
            if element.frame.maxY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
    }

    /// Turns the Crown by `delta` until `condition` holds. A turn made before the screen has taken Crown focus is
    /// lost without a sign, so each attempt waits `within` seconds for the effect and a lost turn is made again; the
    /// effect still has to happen, or the test fails on `condition`. Returns whether it held.
    @MainActor
    @discardableResult
    func rotateCrown(delta: CGFloat, attempts: Int = 3, within timeout: TimeInterval = 1.5,
                     until condition: () -> Bool) -> Bool {
        for _ in 0..<attempts {
            XCUIDevice.shared.rotateDigitalCrown(delta: delta)
            if poll(timeout: timeout, until: condition) { return true }
        }
        return false
    }

    @MainActor
    func assertPlaying(_ playing: Bool, file: StaticString = #filePath, line: UInt = #line) {
        let toggle = app.buttons["watch.player.toggle"]
        XCTAssertTrue(toggle.appears(within: 15), file: file, line: line)
        wait(for: toggle, "value == %@", playing ? "Playing" : "Paused", timeout: 10, file: file, line: line)
    }

    @MainActor
    func assertLabel(_ id: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: app.buttons[id], "label == %@", label, timeout: 10, file: file, line: line)
    }

    @MainActor
    func assertSelected(_ element: XCUIElement, timeout: TimeInterval = 10,
                        file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.satisfies("isSelected == true", within: timeout), "\(element) never became selected",
                      file: file, line: line)
    }

    @MainActor
    var progress: XCUIElement { app.descendants(matching: .any)["watch.player.progress"] }

    /// Current playback position in seconds, read from the progress ring's accessibility value.
    @MainActor
    func elapsed(file: StaticString = #filePath, line: UInt = #line) -> Double {
        XCTAssertTrue(progress.appears(within: 10), file: file, line: line)
        let value = Double(progress.value as? String ?? "")
        XCTAssertNotNil(value, "Unreadable progress value", file: file, line: line)
        return value ?? 0
    }

    /// The position of a player just paused, once its last tick has landed: it reads the same a second apart.
    @MainActor
    func pausedElapsed(file: StaticString = #filePath, line: UInt = #line) -> Double {
        var position = elapsed(file: file, line: line)
        for _ in 0..<5 {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.1))
            let next = elapsed(file: file, line: line)
            if next == position { break }
            position = next
        }
        return position
    }

    @MainActor
    func waitForElapsed(atLeast seconds: Double, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: progress, "value != nil AND value.doubleValue >= %f", seconds, timeout: 12, file: file, line: line)
    }

    @MainActor
    func waitForElapsed(below seconds: Double, file: StaticString = #filePath, line: UInt = #line) {
        wait(for: progress, "value != nil AND value.doubleValue < %f", seconds, timeout: 8, file: file, line: line)
    }

    /// The position reaches `seconds` ± `accuracy`: it follows a seek, a restore or a command to the iPhone, which
    /// land a moment after the control that asked for them.
    @MainActor
    func waitForElapsed(near seconds: Double, accuracy: Double, _ message: String,
                        file: StaticString = #filePath, line: UInt = #line) {
        let reached = progress.satisfies("value != nil AND value.doubleValue >= %f AND value.doubleValue <= %f",
                                         seconds - accuracy, seconds + accuracy, within: 10)
        XCTAssertTrue(reached, "\(message): at \(progress.value as? String ?? "no value"), expected \(seconds) "
                      + "± \(accuracy)", file: file, line: line)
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
        XCTAssertTrue(element.satisfies(format, argument, within: timeout),
                      "\(element) never matched \(format) with \(argument)", file: file, line: line)
    }
}
