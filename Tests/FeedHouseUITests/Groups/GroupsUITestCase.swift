import XCTest

/// Shared helpers for the Groups journeys: the `groups` fixture, the Up Next plan, lazily built shelves and lists.
///
/// The fixture (see `UITestFixtureCatalog`'s Groups doc comment): nine podcasts, five groups (Tech News, Design &
/// Architecture, Interviews, Science, Sports) and a nine-episode queue. Flags: `--feedhouse-groups-none`,
/// `--feedhouse-groups-many`, `--feedhouse-groups-plan`.
///
/// Speed matters (a test has two minutes unless it sets its own `executionTimeAllowance`, and a CI runner is slower
/// than a laptop): frames are read from one snapshot instead of several queries, scroll loops stop at the first sighting,
/// scrolling uses default-velocity drags, and whole lists are read from a single snapshot per scroll position.
class GroupsUITestCase: FeedHouseUITestCase, @unchecked Sendable {
    static let podcastTitles = [
        "The Vergecast", "Hard Fork", "Decoder", "99% Invisible", "Design Matters", "The Urbanist", "Longform",
        "Radiolab", "The Rest Is Football"
    ]

    // MARK: Launch and waiting

    @MainActor
    func launchGroups(_ flags: String...) {
        app.launchArguments += flags
        launch(scenario: "groups")
    }

    @MainActor
    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// The element's frame from one snapshot; `nil` when it doesn't exist.
    @MainActor
    func frame(of target: XCUIElement) -> CGRect? {
        (try? target.snapshot())?.frame
    }

    /// The element's frame, `nil` when it doesn't exist; for rows and headers a lazy list builds only near the screen.
    /// `exists` looks once. A snapshot of a missing element waits for idle and scans the whole tree three times first,
    /// about 5 s a miss on a laptop and 10 s or more on a CI runner, in a loop that expects misses until it has scrolled.
    @MainActor
    func frameIfBuilt(of target: XCUIElement) -> CGRect? {
        target.exists ? frame(of: target) : nil
    }

    @MainActor
    func waitUntil(
        _ message: @autoclosure () -> String, timeout: TimeInterval = 5,
        file: StaticString = #filePath, line: UInt = #line, _ condition: @escaping () -> Bool
    ) {
        if condition() { return }
        let predicate = NSPredicate { _, _ in condition() }
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: predicate, object: nil)], timeout: timeout
        )
        XCTAssertEqual(result, .completed, message(), file: file, line: line)
    }

    @MainActor
    func waitForLabel(
        _ element: XCUIElement, equalTo text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("Expected label “\(text)”, found “\(element.exists ? element.label : "missing")”", file: file, line: line) {
            element.exists && element.label == text
        }
    }

    @MainActor
    func waitForLabel(
        _ element: XCUIElement, containing text: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("Expected label containing “\(text)”, found “\(element.exists ? element.label : "missing")”", file: file, line: line) {
            element.exists && element.label.contains(text)
        }
    }

    @MainActor
    func waitForValue(
        _ element: XCUIElement, _ value: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("Expected value “\(value)”, found “\(element.exists ? String(describing: element.value) : "missing")”", file: file, line: line) {
            element.exists && element.value as? String == value
        }
    }

    @MainActor
    func waitForSelection(
        _ element: XCUIElement, _ selected: Bool,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("Expected \(element) selected == \(selected)", file: file, line: line) {
            element.exists && element.isSelected == selected
        }
    }

    // MARK: Menus, dialogs, navigation

    /// A choice in an open pull-down or picker menu.
    @MainActor
    func menuChoice(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "label == %@ AND (elementType == %d OR elementType == %d)", title,
                XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue
            )
        ).firstMatch
    }

    /// A button of an action sheet or menu; identifiers don't survive in menus, so the visible title also matches.
    @MainActor
    func dialogButton(_ identifier: String, title: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", identifier, title)
        ).firstMatch
    }

    @MainActor
    func tapMenuChoice(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let choice = menuChoice(title)
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "Missing menu choice \(title)", file: file, line: line)
        choice.tap()
    }

    @MainActor
    func goBack(file: StaticString = #filePath, line: UInt = #line) {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 5), file: file, line: line)
        back.tap()
    }

    // MARK: Scrolling

    /// A drag that scrolls `scrollable` by `fraction` of its height; the hold at the end stops any momentum.
    @MainActor
    func drag(_ scrollable: XCUIElement, up: Bool, fraction: CGFloat = 0.5) {
        let startY = up ? 0.5 + fraction / 2 : 0.5 - fraction / 2
        let endY = up ? 0.5 - fraction / 2 : 0.5 + fraction / 2
        let start = scrollable.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY))
        let end = scrollable.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
    }

    /// Top of the playback dock (expanded or compact); content below it can't be tapped.
    @MainActor
    private func dockTop(window: CGRect) -> CGFloat {
        let dock = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR identifier == %@", "playback.dock.expanded", "playback.dock.compact")
        ).firstMatch
        return frame(of: dock).map { min(window.maxY, $0.minY) } ?? window.maxY
    }

    /// Bottom edge of the navigation bar, where scrolling content becomes tappable.
    @MainActor
    private func navigationBottom() -> CGFloat {
        frame(of: app.navigationBars.firstMatch)?.maxY ?? 100
    }

    /// Whether `rect` sits fully inside `window`, between `topInset` and the dock.
    @MainActor
    private func fits(_ rect: CGRect, in window: CGRect, topInset: CGFloat, avoidingDock: Bool) -> Bool {
        guard rect.width > 0, rect.height > 0, rect.minX >= window.minX - 1, rect.maxX <= window.maxX + 1 else {
            return false
        }
        let bottom = avoidingDock ? dockTop(window: window) - 4 : window.maxY
        return rect.minY >= topInset && rect.maxY <= bottom
    }

    /// Whether `target` sits fully inside the window, between `topInset` and the dock. Judged from frames: asking
    /// an off-screen element for `isHittable` fails the test.
    @MainActor
    func isVisible(_ target: XCUIElement, topInset: CGFloat = 0, avoidingDock: Bool = false) -> Bool {
        guard let rect = frameIfBuilt(of: target) else { return false }
        return fits(rect, in: app.frame, topInset: topInset, avoidingDock: avoidingDock)
    }

    // The scroll loops below stop at the first sighting and read each screen once per pass. A `for … where`
    // filter would not stop: it re-reads the screen on every remaining pass, and each read is a snapshot that
    // takes seconds on a loaded runner.

    /// Scrolls `list` until `target` is clear of the navigation bar and the dock. `topInset` defaults to the
    /// navigation bar's bottom edge.
    @MainActor
    func scroll(
        to target: XCUIElement, in list: XCUIElement, topInset: CGFloat? = nil, avoidingDock: Bool = true,
        maxDrags: Int = 10, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(list.waitForExistence(timeout: 5), "Missing list", file: file, line: line)
        let inset = topInset ?? navigationBottom()
        let window = app.frame
        for _ in 0 ..< maxDrags {
            let rect = frameIfBuilt(of: target)
            if let rect, fits(rect, in: window, topInset: inset, avoidingDock: avoidingDock) { break }
            // A third of the list: half-list drags can step over the window between a pinned header and the dock.
            drag(list, up: !(rect.map { $0.minY < inset } ?? false), fraction: 0.3)
        }
        XCTAssertTrue(
            isVisible(target, topInset: inset, avoidingDock: avoidingDock),
            "Couldn't scroll \(target) into view", file: file, line: line
        )
    }

    /// Scrolls `list` back until `marker` (something at its very top) is clear of the navigation bar.
    @MainActor
    func scrollToTop(of list: XCUIElement, until marker: XCUIElement) {
        let inset = navigationBottom()
        for _ in 0 ..< 6 {
            if frameIfBuilt(of: marker).map({ $0.minY >= inset }) == true { break }
            list.swipeDown()
        }
    }

    /// Flings `list` toward its end until `target` (something at the very bottom) is clear of the dock.
    @MainActor
    func scrollToBottom(of list: XCUIElement, until target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let inset = navigationBottom()
        for _ in 0 ..< 4 {
            if isVisible(target, topInset: inset, avoidingDock: true) { break }
            list.swipeUp()
        }
        XCTAssertTrue(
            isVisible(target, topInset: inset, avoidingDock: true),
            "Couldn't scroll \(target) into view", file: file, line: line
        )
    }

    /// A horizontal drag along `y` (window points); the hold at the end stops any momentum.
    @MainActor
    func dragHorizontally(atY y: CGFloat, towardsLeading: Bool) {
        let normalizedY = min(max(y / app.frame.height, 0.02), 0.98)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: towardsLeading ? 0.9 : 0.2, dy: normalizedY))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: towardsLeading ? 0.25 : 0.85, dy: normalizedY))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
    }

    /// Scrolls a horizontal strip (shelf or chip bar) along `y` until `target` is fully on screen.
    @MainActor
    func revealHorizontally(
        _ target: XCUIElement, atY y: CGFloat,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let window = app.frame
        for _ in 0 ..< 8 {
            let rect = frame(of: target)
            if let rect, fits(rect, in: window, topInset: 0, avoidingDock: false) { break }
            dragHorizontally(atY: y, towardsLeading: !(rect.map { $0.midX < window.minX } ?? false))
        }
        XCTAssertTrue(isVisible(target), "Couldn't scroll \(target) into view", file: file, line: line)
    }

    /// Scrolls a horizontal shelf until its lazily built card is on screen.
    @MainActor
    func revealShelfCard(
        _ identifier: String, in shelfIdentifier: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let shelf = element(shelfIdentifier)
        XCTAssertTrue(shelf.waitForExistence(timeout: 5), "Missing shelf \(shelfIdentifier)", file: file, line: line)
        revealHorizontally(element(identifier), atY: frame(of: shelf)?.midY ?? 330, file: file, line: line)
    }

    /// Selects a dock tab. While the dock is compact its tab buttons are not tappable: tapping the selected-tab button
    /// expands it first.
    @MainActor
    func selectTab(_ visibleLabel: String, file: StaticString = #filePath, line: UInt = #line) {
        let compact = element("playback.dock.compact")
        let button = tab(visibleLabel)
        XCTAssertTrue(
            button.waitForExistence(timeout: 5) || compact.exists, "Missing the dock", file: file, line: line
        )
        if compact.exists {
            element("playback.dock.selectedTab").tap()
            XCTAssertTrue(compact.waitForNonExistence(timeout: 5), "The dock stayed compact", file: file, line: line)
        }
        XCTAssertTrue(button.waitForExistence(timeout: 5), file: file, line: line)
        button.tap()
    }

    // MARK: Library and groups

    @MainActor
    func openLibrary(file: StaticString = #filePath, line: UInt = #line) {
        selectTab("Library", file: file, line: line)
        let filter = element("library.filter")
        if !filter.waitForExistence(timeout: 2) {
            selectTab("Library", file: file, line: line)
        }
        XCTAssertTrue(filter.waitForExistence(timeout: 5), "Library root didn't appear", file: file, line: line)
    }

    /// Library → Groups shelf → the group's detail.
    @MainActor
    func openGroupFromLibrary(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        openLibrary(file: file, line: line)
        scrollLibraryToTop()
        revealShelfCard("library.group.\(name)", in: "library.groups", file: file, line: line)
        element("library.group.\(name)").tap()
        XCTAssertTrue(
            element("group.detail.subtitle").waitForExistence(timeout: 5), "\(name) detail didn't open",
            file: file, line: line
        )
    }

    @MainActor
    func detailSubtitle() -> XCUIElement { element("group.detail.subtitle") }

    @MainActor
    func podcastRow(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier == %@ OR label BEGINSWITH %@", "library.podcast.\(title)", "\(title), "
            )
        ).firstMatch
    }

    @MainActor
    private func scrollLibraryToTop() {
        let list = app.collectionViews.firstMatch
        let shelf = element("library.groups")
        for _ in 0 ..< 4 {
            if frame(of: shelf).map({ $0.minY > 200 }) == true { break }
            list.swipeDown()
        }
    }

    /// Library → podcast detail, scrolling the list to the podcast's row.
    @MainActor
    func openPodcastFromLibrary(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        openLibrary(file: file, line: line)
        scrollLibraryToTop()
        let row = podcastRow(title)
        scroll(to: row, in: app.collectionViews.firstMatch, file: file, line: line)
        row.tap()
        XCTAssertTrue(
            app.buttons["podcast.more"].waitForExistence(timeout: 5), "\(title) detail didn't open",
            file: file, line: line
        )
    }

    /// The fixture podcasts whose Library rows (by identifier or "<title>, <author>" label) are built under `root`,
    /// read from a single snapshot.
    @MainActor
    private func podcastTitles(in root: XCUIElement) -> Set<String> {
        guard let snapshot = try? root.snapshot() else { return [] }
        var found = Set<String>()
        func walk(_ node: any XCUIElementSnapshot) {
            if let title = Self.podcastTitles.first(where: {
                node.identifier == "library.podcast.\($0)" || node.label.hasPrefix("\($0), ")
            }) {
                found.insert(title)
            }
            node.children.forEach(walk)
        }
        walk(snapshot)
        return found
    }

    /// The fixture podcasts the Library lists: read at the top, after a fling to the bottom, then back at the top.
    /// Rows beyond the screen are built a little ahead, and nine rows fit in two screens.
    @MainActor
    func listedPodcastTitles() -> Set<String> {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        scrollLibraryToTop()
        func titles() -> Set<String> { podcastTitles(in: list) }
        var found = titles()
        list.swipeUp()
        found.formUnion(titles())
        list.swipeDown()
        scrollLibraryToTop()
        return found
    }

    // MARK: Up Next

    @MainActor
    func openUpNext(file: StaticString = #filePath, line: UInt = #line) {
        selectTab("Up Next", file: file, line: line)
        XCTAssertTrue(element("queue.list").waitForExistence(timeout: 5), "Up Next list didn't appear", file: file, line: line)
    }

    /// A chip on the Up Next bar: a group's name, or `allGroups` for the chip that opens the Groups sheet.
    @MainActor
    func chip(_ name: String) -> XCUIElement { element("queue.chip.\(name)") }

    /// Vertical middle of the Up Next bar, for dragging it sideways. All groups is always on the bar.
    @MainActor
    var groupsBarMidY: CGFloat { frame(of: chip("allGroups"))?.midY ?? 190 }

    @MainActor
    func tapChip(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let target = chip(name)
        XCTAssertTrue(target.waitForExistence(timeout: 5), "Missing chip \(name)", file: file, line: line)
        revealHorizontally(target, atY: groupsBarMidY, file: file, line: line)
        target.tap()
    }

    /// The bar's ✕, which leads it while a plan is chosen.
    @MainActor
    var clearPlanButton: XCUIElement { element("queue.plan.clear") }

    @MainActor
    func openGroupsSheet(file: StaticString = #filePath, line: UInt = #line) {
        tapChip("allGroups", file: file, line: line)
        XCTAssertTrue(element("queue.groups.sheet").waitForExistence(timeout: 5), "Groups sheet didn't open", file: file, line: line)
    }

    @MainActor
    func closeGroupsSheet(file: StaticString = #filePath, line: UInt = #line) {
        let done = element("queue.groups.done")
        XCTAssertTrue(done.waitForExistence(timeout: 5), file: file, line: line)
        done.tap()
        XCTAssertTrue(element("queue.groups.sheet").waitForNonExistence(timeout: 5), "Groups sheet stayed open", file: file, line: line)
    }

    @MainActor
    func scrollQueueToTop() {
        let list = element("queue.list")
        let subtitle = app.staticTexts["queue.subtitle"]
        for _ in 0 ..< 5 {
            // Scrolled away, the subtitle isn't built: `exists` says so at once, where a snapshot would retry for
            // seconds first.
            if subtitle.exists, frame(of: subtitle).map({ $0.minY > 140 }) == true { break }
            list.swipeDown()
        }
    }

    @MainActor
    func scrollQueue(to target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        scrollQueueToTop()
        let barBottom = frame(of: chip("allGroups"))?.maxY
        scroll(
            // The pinned bar's backdrop softens rows for about 24pt below the chips; rows there aren't clear yet.
            to: target, in: element("queue.list"), topInset: barBottom.map { $0 + 28 } ?? 200, maxDrags: 12,
            file: file, line: line
        )
    }

    /// Everything the Up Next list shows, top to bottom, found by scrolling the whole list: `section:<name>` for a
    /// plan header (`everythingElse` and `addedByYou` for the last one) and `row:<episode guid>` for an episode.
    @MainActor
    func queueSequence() -> [String] {
        let list = element("queue.list")
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        scrollQueueToTop()
        var sequence: [String] = []
        var idleSteps = 0
        for _ in 0 ..< 12 where idleSteps < 2 {
            let before = sequence.count
            for token in visibleQueueTokens(in: list) where !sequence.contains(token) {
                sequence.append(token)
            }
            idleSteps = sequence.count == before ? idleSteps + 1 : 0
            drag(list, up: true, fraction: 0.4)
        }
        // Scrolling down collapses the dock; scrolling back to the top brings the tabs back.
        scrollQueueToTop()
        return sequence
    }

    /// Plan headers and episode rows currently built, top to bottom, from one snapshot of the list.
    @MainActor
    private func visibleQueueTokens(in list: XCUIElement) -> [String] {
        guard let root = try? list.snapshot() else { return [] }
        let listFrame = root.frame
        var tokens: [(token: String, minY: CGFloat)] = []
        func walk(_ node: any XCUIElementSnapshot) {
            let identifier = node.identifier
            let isSection = identifier.hasPrefix("queue.plan.section.")
            if (isSection || identifier.hasPrefix("queue.row.")), node.elementType != .image {
                let frame = node.frame
                let token = isSection
                    ? "section:" + identifier.dropFirst("queue.plan.section.".count)
                    : identifier.split(separator: ":").last.map { "row:" + $0 }
                if let token, frame.width > 0, frame.height > 0, frame.intersects(listFrame),
                   !tokens.contains(where: { $0.token == token }) {
                    tokens.append((token, frame.minY))
                }
            }
            node.children.forEach(walk)
        }
        walk(root)
        return tokens.sorted { $0.minY < $1.minY }.map(\.token)
    }

    /// Asserts `expected` appear in `sequence` in that order (other entries may sit between them).
    @MainActor
    func assertOrder(
        _ sequence: [String], _ expected: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var previous = -1
        for token in expected {
            guard let index = sequence.firstIndex(of: token) else {
                XCTFail("Missing \(token) in \(sequence)", file: file, line: line)
                return
            }
            XCTAssertGreaterThan(index, previous, "\(token) is out of order in \(sequence)", file: file, line: line)
            previous = index
        }
    }
}
