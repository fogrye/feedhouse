import XCTest

class PodKnotUITestCase: XCTestCase {
    @MainActor
    let app = XCUIApplication()

    @MainActor
    func launch(
        scenario: String,
        resetState: Bool = true,
        environment: [String: String] = [:]
    ) {
        app.terminate()
        app.launchEnvironment = [
            "PODKNOT_UI_TESTING": "1",
            "PODKNOT_SCENARIO": scenario
        ]
        app.launchEnvironment.merge(environment) { _, new in new }
        if resetState {
            app.launchEnvironment["PODKNOT_RESET_STATE"] = "1"
        }
        app.launch()
    }

    @MainActor
    func tab(_ visibleLabel: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", visibleLabel)).firstMatch
    }
}
