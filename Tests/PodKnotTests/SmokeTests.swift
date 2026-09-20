import XCTest
import PodKnot
import PodKnotCore

final class SmokeTests: XCTestCase {
    func testAppAndCoreLink() {
        _ = FeedID(rawValue: "smoke")
    }
}
