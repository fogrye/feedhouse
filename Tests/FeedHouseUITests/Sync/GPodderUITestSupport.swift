import XCTest

/// gPodder account setup shared by the sync suites; the defaults match `GPodderTestServer`'s account.
extension FeedHouseUITestCase {
    @MainActor
    func openGPodderSettings() {
        // Switching tabs keeps a pushed gPodder page; reselecting Settings returns to its root.
        let settings = tab("Settings")
        settings.tap()
        let gPodder = app.buttons["settings.sync.gpodder"]
        if !gPodder.waitForExistence(timeout: 2) {
            settings.tap()
        }
        XCTAssertTrue(gPodder.waitForExistence(timeout: 5))
        gPodder.tap()
    }

    /// Local changes wait for the scheduled exchange; Sync Now sends them and waits for the account to settle.
    @MainActor
    func syncGPodderNow() {
        openGPodderSettings()
        let syncNow = app.buttons["sync.now"]
        XCTAssertTrue(syncNow.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true"), object: syncNow
        )
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed)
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
