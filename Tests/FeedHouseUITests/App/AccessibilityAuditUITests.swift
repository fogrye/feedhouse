import XCTest

/// Report-only sweep of the main screens: each mode screenshots them and runs the accessibility audit.
/// Audit issues never fail a test; they go to the "Accessibility audit" attachment and stdout.
/// A screen the sweep can't reach does fail, so a green run means every screen was looked at.
///
/// Text size comes from a launch argument. Dark mode can't be set from here (`XCUIDevice.appearance`
/// reports success but the app stays light), so the dark sweeps skip unless the simulator is already dark:
/// `xcrun simctl ui <udid> appearance dark`, and `light` before the light sweeps.
final class AccessibilityAuditUITests: FeedHouseUITestCase, @unchecked Sendable {
    private struct Mode {
        let name: String
        let dark: Bool
        let largeText: Bool

        var contentSize: String {
            largeText ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"
        }
    }

    private struct Finding {
        let screen: String
        let type: String
        let summary: String
        let detail: String
        /// Identifier and label; the frame is kept apart because it shifts between captures of one element.
        let element: String
        let frame: String

        var key: String { "[\(type)] \(summary) | \(element)" }
    }

    @MainActor private var mode: Mode?
    @MainActor private var screens: [String] = []
    @MainActor private var unreached: [String] = []
    @MainActor private var findings: [Finding] = []
    @MainActor private var notes: [String] = []

    @MainActor
    func testLightDefaultText() throws {
        try sweep(Mode(name: "Light L", dark: false, largeText: false))
    }

    @MainActor
    func testDarkDefaultText() throws {
        try sweep(Mode(name: "Dark L", dark: true, largeText: false))
    }

    @MainActor
    func testLightAccessibilityXXXL() throws {
        try sweep(Mode(name: "Light AX5", dark: false, largeText: true))
    }

    @MainActor
    func testDarkAccessibilityXXXL() throws {
        try sweep(Mode(name: "Dark AX5", dark: true, largeText: true))
    }

    /// The report is written here because a failed interaction ends the test body without running its `defer`s.
    override func tearDown() {
        MainActor.assumeIsolated { report() }
        super.tearDown()
    }

    @MainActor
    private func sweep(_ mode: Mode) throws {
        self.mode = mode
        try verifyAppearance()

        // Every screen starts from a fresh launch, so one that goes wrong doesn't take the rest with it.
        // Rich library: six episodes, continue-listening rows, history, a podcast without artwork.
        let rich = ["--feedhouse-many-episodes", "--feedhouse-home-recent-listening", "--feedhouse-library-date-order"]
        visit("Home", flags: rich, scrolling: true) {
            tab("Home").tap()
            return app.navigationBars["Home"]
        }
        visit("Library", flags: rich, scrolling: true) {
            tab("Library").tap()
            return app.buttons["library.history"]
        }
        visit("Podcast detail", flags: rich, scrolling: true) {
            openLibraryPodcast()
            let title = app.staticTexts["podcast.detail.title"]
            if title.waitForExistence(timeout: 5) {
                // The title grows with Dynamic Type: 33 pt at L, 69 pt at AX5.
                let height = title.frame.height
                notes.append("podcast.detail.title height: \(Int(height)) pt")
                XCTAssertEqual(height > 50, mode.largeText, "\(mode.contentSize) didn't apply (title \(height) pt)")
            }
            return title
        }
        visit("Episode detail", flags: rich, scrolling: true) {
            openLibraryEpisode(named: "First Coordinates")
            return app.staticTexts["episode.detail.title"]
        }
        visit("History", flags: rich) {
            tab("Library").tap()
            let history = app.buttons["library.history"]
            if history.waitForExistence(timeout: 5) { history.tap() }
            return app.navigationBars["History"]
        }
        visit("Up Next") {
            tab("Up Next").tap()
            return app.descendants(matching: .any)["queue.list"]
        }
        visit("Settings", scrolling: true) {
            tab("Settings").tap()
            return app.descendants(matching: .any)["settings.root"]
        }
        visit("Sync settings") {
            tab("Settings").tap()
            let gPodder = app.buttons["settings.sync.gpodder"]
            let settings = app.descendants(matching: .any)["settings.root"]
            // At AX5 the list builds this row lazily, so scroll before asking whether it exists.
            for _ in 0 ..< 4 where !(gPodder.exists && gPodder.isHittable) {
                settings.swipeUp()
            }
            XCTAssertTrue(gPodder.isHittable)
            gPodder.tap()
            return app.textFields["sync.serverURL"]
        }
        visit("Expanded player", scrolling: true) { openPlayer() }
        visit("Player queue") {
            let queue = app.buttons["player.queue"]
            reveal(queue, in: openPlayer())
            queue.tap()
            return app.descendants(matching: .any)["player.queue.expanded"]
        }
        visit("Speed menu") {
            let speed = app.buttons["player.speed"]
            reveal(speed, in: openPlayer())
            speed.tap()
            return app.menuItems["0.5×"]
        }
        // A real Downloads row, and a transcript page with its transcribe button (never tapped: it fetches a model).
        visit("Downloads", scenario: "offlineDownloaded") {
            openDownloadsFromLibrary()
            return app.descendants(matching: .any)["downloads.list"]
        }
        visit("Transcript", scenario: "offlineDownloaded") {
            openLibraryEpisode(named: "First Coordinates")
            let transcript = app.buttons["episode.transcript"]
            reveal(transcript, in: app)
            transcript.tap()
            return app.descendants(matching: .any)["transcript.status"]
        }
        visit("Chapter picker", scenario: "playerChapters") {
            let chapters = app.buttons["player.chapters"]
            reveal(chapters, in: openPlayer())
            chapters.tap()
            return app.descendants(matching: .any)["chapters.list"]
        }
        visit("Find Podcasts", scenario: "directorySearch") { openFindPodcasts() }
        visit("Find Podcasts results", scenario: "directorySearch") {
            let search = openFindPodcasts()
            if search.exists { typeText("Atlas\n", into: search) }
            return app.buttons["directory.result.atlas"]
        }
    }

    /// The simulator's appearance, read off the app itself: a light screen averages well above mid-grey.
    @MainActor
    private func verifyAppearance() throws {
        guard let mode else { return }
        launchSweep("populated")
        XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
        let brightness = String(format: "%.2f", Self.averageBrightness(of: app.screenshot().image))
        let dark = (Double(brightness) ?? 1) < 0.5
        guard dark == mode.dark else {
            let wanted = mode.dark ? "dark" : "light"
            throw XCTSkip("Simulator is \(dark ? "dark" : "light") (Home brightness \(brightness)). "
                + "For \(mode.name) run: xcrun simctl ui <udid> appearance \(wanted)")
        }
        notes.append("Home average brightness: \(brightness) (\(dark ? "dark" : "light"))")
    }

    @MainActor
    private func visit(
        _ screen: String, scenario: String = "populated", flags: [String] = [], scrolling: Bool = false,
        file: StaticString = #filePath, line: UInt = #line, open: () -> XCUIElement
    ) {
        launchSweep(scenario, flags: flags)
        capture(screen, when: open(), scrolling: scrolling, file: file, line: line)
    }

    /// Each launch gets only its own flags plus this mode's text size.
    @MainActor
    private func launchSweep(_ scenario: String, flags: [String] = []) {
        app.launchArguments = flags + ["-UIPreferredContentSizeCategoryName", mode?.contentSize ?? ""]
        launch(scenario: scenario)
    }

    /// Opens Find Podcasts from the Library and returns its search field.
    @MainActor
    private func openFindPodcasts() -> XCUIElement {
        tab("Library").tap()
        let addMenu = app.buttons["library.add"]
        if addMenu.waitForExistence(timeout: 5) { addMenu.tap() }
        let add = app.buttons["library.addPodcast"]
        if add.waitForExistence(timeout: 5) { add.tap() }
        return app.searchFields["Podcast name or feed link"]
    }

    /// Screenshots and audits the screen once `marker` appears; with `scrolling`, also one swipe further down.
    @MainActor
    private func capture(
        _ screen: String, when marker: XCUIElement, scrolling: Bool, file: StaticString, line: UInt
    ) {
        let modeName = mode?.name ?? ""
        screens.append(screen)
        guard marker.waitForExistence(timeout: 5) else {
            unreached.append(screen)
            XCTFail("\(modeName): \(screen) wasn't reached", file: file, line: line)
            return
        }
        attachScreenshot(named: "\(modeName) - \(screen)")
        audit(screen)
        guard scrolling else { return }
        // The expanded player scrolls itself; everywhere else the app's main scroll view sits under the centre.
        (marker.identifier == "player.nowPlaying" ? marker : app).swipeUp()
        attachScreenshot(named: "\(modeName) - \(screen) (scrolled)")
        audit(screen)
    }

    @MainActor
    private func audit(_ screen: String) {
        do {
            try app.performAccessibilityAudit { issue in
                // One snapshot instead of a query per attribute; a vanished element just goes unnamed.
                let snapshot = try? issue.element?.snapshot()
                let frame = snapshot?.frame.integral ?? .zero
                let finding = Finding(
                    screen: screen,
                    type: Self.name(of: issue.auditType),
                    summary: issue.compactDescription,
                    detail: issue.detailedDescription,
                    element: snapshot.map {
                        "id \($0.identifier.isEmpty ? "-" : $0.identifier), label \"\($0.label)\""
                    } ?? "(no element)",
                    frame: "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
                )
                if !self.findings.contains(where: { $0.screen == screen && $0.key == finding.key }) {
                    self.findings.append(finding)
                }
                return true
            }
        } catch {
            notes.append("\(screen): audit threw \(error.localizedDescription)")
        }
    }

    /// Issues on three or more screens (the dock, the mini player) are listed once, then each screen's own.
    @MainActor
    private func report() {
        guard let mode, !screens.isEmpty else { return }
        let screensByKey = Dictionary(grouping: findings, by: \.key).mapValues { $0.map(\.screen) }
        let shared = screensByKey.filter { $0.value.count >= 3 }
        var seen = Set<String>()
        let distinct = findings.filter { seen.insert($0.key).inserted }
        let byType = Dictionary(grouping: distinct, by: \.type)
        var lines = [
            "Accessibility audit - \(mode.name) (\(mode.contentSize))",
            "Screens visited (\(screens.count)): \(screens.joined(separator: ", "))",
            "Unreached: \(unreached.isEmpty ? "none" : unreached.joined(separator: ", "))",
            "Issues: \(distinct.count) distinct, \(findings.count) counting each screen"
        ]
        lines += byType.keys.sorted().map { "  \($0): \(byType[$0]?.count ?? 0)" }
        lines += notes
        if !shared.isEmpty {
            lines += ["", "== On 3+ screens (\(shared.count)) =="]
            for finding in distinct where shared[finding.key] != nil {
                lines.append(finding.key)
                lines.append("    screens: \((shared[finding.key] ?? []).joined(separator: ", "))")
                lines.append("    \(finding.detail)")
            }
        }
        for screen in screens {
            let issues = findings.filter { $0.screen == screen && shared[$0.key] == nil }
            guard !issues.isEmpty else { continue }
            lines += ["", "== \(screen) (\(issues.count)) =="]
            for issue in issues {
                lines.append("\(issue.key) | frame \(issue.frame)")
                lines.append("    \(issue.detail)")
            }
        }
        let text = lines.joined(separator: "\n")
        print("\n----- \(lines[0]) -----\n\(text)\n----- end of report -----\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "Accessibility audit - \(mode.name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Mean of R, G and B over the image, 0 (black) to 1 (white), from a 16×16 downscale.
    private static func averageBrightness(of image: UIImage) -> Double {
        let side = 16
        guard let cgImage = image.cgImage,
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return 1 }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return 1 }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        let total = (0 ..< side * side).reduce(0) { sum, pixel in
            sum + Int(bytes[pixel * 4]) + Int(bytes[pixel * 4 + 1]) + Int(bytes[pixel * 4 + 2])
        }
        return Double(total) / Double(side * side * 3 * 255)
    }

    private static func name(of type: XCUIAccessibilityAuditType) -> String {
        switch type {
        case .contrast: "contrast"
        case .elementDetection: "element detection"
        case .hitRegion: "hit region"
        case .sufficientElementDescription: "element description"
        case .dynamicType: "dynamic type"
        case .textClipped: "text clipped"
        case .trait: "trait"
        default: "type \(type.rawValue)"
        }
    }
}
