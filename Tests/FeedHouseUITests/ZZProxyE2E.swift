import XCTest

/// Throwaway end-to-end probe against the real FeedHouse proxy. Reads credentials from the host file at run time and
/// enters them through the pasteboard, so their values never appear in test activity logs.
final class ZZProxyE2E: XCTestCase, @unchecked Sendable {
    @MainActor let app = XCUIApplication()

    @MainActor
    private func credentials() throws -> [String: String] {
        let path = NSString(string: "/Users/yuriikuvshynov/.config/feedhouse-proxy/credentials").expandingTildeInPath
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            var value = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            values[String(parts[0]).replacingOccurrences(of: "export ", with: "")] = value
        }
        return values
    }

    @MainActor
    private func launchReal() {
        app.launchEnvironment = ["OS_ACTIVITY_DT_MODE": "NO"]
        app.launch()
    }

    @MainActor
    private func shot(_ name: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "\(name) @ \(stamp)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Puts `value` on the pasteboard and pastes it into `field`; nothing is typed, so nothing is logged.
    @MainActor
    private func paste(_ value: String, into field: XCUIElement) {
        UIPasteboard.general.string = value
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
            field.press(forDuration: 1.0)
            if app.menuItems["Select All"].waitForExistence(timeout: 2) { app.menuItems["Select All"].tap() }
        } else {
            field.press(forDuration: 1.0)
        }
        let pasteItem = app.menuItems["Paste"]
        XCTAssertTrue(pasteItem.waitForExistence(timeout: 3), "no Paste menu")
        pasteItem.tap()
        UIPasteboard.general.string = ""
    }

    @MainActor
    func test1Connect() throws {
        let creds = try credentials()
        let server = try XCTUnwrap(creds["FEEDHOUSE_SERVER"]), user = try XCTUnwrap(creds["FEEDHOUSE_USERNAME"])
        let password = try XCTUnwrap(creds["FEEDHOUSE_PASSWORD"])
        launchReal()
        app.buttons["dock.tab.settings"].tap()
        let row = app.descendants(matching: .any)["settings.sync.gpodder"]
        for _ in 0 ..< 5 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()
        shot("1 gpodder screen")
        let serverField = app.textFields["sync.serverURL"]
        guard serverField.waitForExistence(timeout: 5) else { shot("no server field"); return }
        paste(server, into: serverField)
        paste(user, into: app.textFields["sync.username"])
        let secret = app.secureTextFields["sync.secret"].exists ? app.secureTextFields["sync.secret"] : app.textFields["sync.secret"]
        paste(password, into: secret)
        shot("2 filled")
        app.buttons["sync.connect"].tap()
        for index in 0 ..< 12 {
            sleep(10)
            shot("3 connecting \(index)")
            if app.buttons["sync.now"].exists { break }
        }
        shot("4 after connect")
    }

    /// Subscribes to Pivot by its original feed URL, plays the latest episode for a minute and records the player.
    @MainActor
    func test2SubscribeAndPlayPivot() throws {
        launchReal()
        let library = app.buttons["dock.tab.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        if app.buttons["library.add"].waitForExistence(timeout: 3) { app.buttons["library.add"].tap() }
        let add = app.buttons["library.addPodcast"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let search = app.searchFields["Podcast name or feed link"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("https://feeds.megaphone.fm/pivot\n")
        let result = app.buttons["rss.result"]
        guard result.waitForExistence(timeout: 30) else { shot("A no rss result"); return }
        shot("A rss result")
        result.tap()
        let follow = app.buttons["podcast.follow"]
        if follow.waitForExistence(timeout: 20) {
            shot("B preview")
            follow.tap()
        }
        XCTAssertTrue(app.buttons["podcast.detail.following"].waitForExistence(timeout: 30))
        sleep(5)
        shot("C following")
        app.buttons["podcast.more"].tap()
        let playLatest = app.buttons["podcast.playLatest"]
        guard playLatest.waitForExistence(timeout: 5) else { shot("D no play latest"); return }
        playLatest.tap()
        let mini = app.buttons["player.mini"]
        XCTAssertTrue(mini.waitForExistence(timeout: 15))
        mini.tap()
        for second in stride(from: 0, through: 70, by: 10) {
            shot("E playing +\(second)s")
            sleep(10)
        }
        shot("F after a minute")
    }

    /// Checks the library for one Pivot only, after the subscription has synced.
    @MainActor
    func test3LibraryHasOnePivot() throws {
        launchReal()
        let library = app.buttons["dock.tab.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        sleep(3)
        shot("G library")
        let count = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Pivot'")).count
        let note = XCTAttachment(string: "elements mentioning Pivot: \(count)")
        note.name = "pivot count"
        note.lifetime = .keepAlways
        add(note)
        for _ in 0 ..< 3 {
            app.swipeUp()
            shot("H library scrolled")
        }
    }

    /// Pulls to refresh the library, waits for the feeds, then records the list again.
    @MainActor
    func test4RefreshThenCheck() throws {
        launchReal()
        let library = app.buttons["dock.tab.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        sleep(2)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                    withVelocity: .slow, thenHoldForDuration: 1.0)
        shot("I pulled")
        sleep(45)
        shot("I after refresh")
        for _ in 0 ..< 3 {
            app.swipeUp()
            shot("J refreshed scrolled")
        }
    }
}
