import XCTest

/// gPodder account setup shared by the sync suites; the defaults match `GPodderTestServer`'s account.
extension FeedHouseUITestCase {
    /// Opens the gPodder page from the Settings tab. Switching tabs keeps a pushed gPodder page, so the tab either
    /// lands on the page or shows the Settings root, whose row opens it. Whichever shows first decides; guessing
    /// the root row with a short timeout costs a failed wait, its hierarchy capture and a second tap.
    @MainActor
    func openGPodderSettings() {
        tab("Settings").tap()
        let row = app.buttons["settings.sync.gpodder"]
        let page = app.navigationBars["gPodder Server"]
        let landed = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in row.exists || page.exists }, object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [landed], timeout: 7), .completed, "Settings showed neither the gPodder row nor its page")
        if !page.exists {
            row.tap()
        }
    }

    /// Local changes wait for the scheduled exchange; Sync Now sends them and waits for the account to settle.
    /// `beforeTap` runs once Sync Now is enabled, right before it is tapped.
    @MainActor
    func syncGPodderNow(beforeTap: () -> Void = {}) {
        openGPodderSettings()
        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: syncNow
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed)
        beforeTap()
        syncNow.tap()
        let configured = app.descendants(matching: .any)["sync.configured"]
        XCTAssertTrue(configured.waitForExistence(timeout: 20), app.descendants(matching: .any)["sync.configured.offline"].label)
    }

    @MainActor
    func fillGPodderCredentials(
        serverURL: URL, username: String = "ui-request-user", secret: String = "ui-request-password"
    ) {
        let server = app.textFields["sync.serverURL"]
        XCTAssertTrue(server.waitForExistence(timeout: 5))
        server.tap()
        server.typeText(serverURL.absoluteString)
        let user = app.textFields["sync.username"]
        user.tap()
        user.typeText(username + "\n")
        typeText(secret + "\n", into: app.textFields["sync.secret"])
    }

    @MainActor
    func connectGPodder(
        to serverURL: URL,
        username: String = "ui-request-user",
        password: String = "ui-request-password",
        timeout: TimeInterval = 15
    ) {
        openGPodderSettings()
        fillGPodderCredentials(serverURL: serverURL, username: username, secret: password)
        let connect = app.buttons["sync.connect"]
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync.configured"].waitForExistence(timeout: timeout))
    }

    /// Waits until the server has seen a request after `start` that satisfies `matches`.
    @MainActor
    func waitForRequest(
        on server: GPodderTestServer, after start: Int = 0, timeout: TimeInterval = 15,
        file: StaticString = #filePath, line: UInt = #line,
        where matches: @escaping @Sendable (GPodderTestRequest) -> Bool
    ) {
        let seen = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in server.orderedRequests.dropFirst(start).contains(where: matches) },
            object: nil
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [seen], timeout: timeout), .completed,
            "Requests: \(server.orderedRequests.map { "\($0.method) \($0.path)?\($0.query ?? "")" })",
            file: file, line: line
        )
    }
}
