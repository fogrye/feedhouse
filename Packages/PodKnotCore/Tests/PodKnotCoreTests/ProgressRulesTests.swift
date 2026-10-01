import Foundation
import XCTest
@testable import PodKnotCore

final class ProgressRulesTests: XCTestCase {
    func testNormalizedPositionRejectsNegativeAndNonFiniteValues() {
        XCTAssertEqual(ProgressRules.normalizedPosition(-1), 0)
        XCTAssertEqual(ProgressRules.normalizedPosition(.infinity), 0)
    }

    func testClampedPositionStaysWithinKnownDuration() {
        XCTAssertEqual(ProgressRules.clampedPosition(120, duration: 100), 100)
        XCTAssertEqual(ProgressRules.clampedPosition(12, duration: nil), 12)
    }

    func testCanSeekRequiresPositiveFiniteDuration() {
        XCTAssertFalse(ProgressRules.canSeek(duration: nil))
        XCTAssertFalse(ProgressRules.canSeek(duration: 0))
        XCTAssertFalse(ProgressRules.canSeek(duration: .infinity))
        XCTAssertTrue(ProgressRules.canSeek(duration: 1))
    }

    func testRestoredPositionRestartsInvalidOrNearlyFinishedProgress() {
        XCTAssertEqual(ProgressRules.restoredPosition(.nan, duration: 100), 0)
        XCTAssertEqual(ProgressRules.restoredPosition(94.9, duration: 100), 94.9)
        XCTAssertEqual(ProgressRules.restoredPosition(95, duration: 100), 0)
        XCTAssertEqual(ProgressRules.restoredPosition(120, duration: 100), 0)
        XCTAssertEqual(ProgressRules.restoredPosition(-5, duration: nil), 0)
    }

    func testIsCompleteAtNinetyFivePercentOfAValidDuration() {
        XCTAssertFalse(ProgressRules.isComplete(position: 94.9, duration: 100))
        XCTAssertTrue(ProgressRules.isComplete(position: 95, duration: 100))
        XCTAssertFalse(ProgressRules.isComplete(position: 100, duration: 0))
        XCTAssertFalse(ProgressRules.isComplete(position: .infinity, duration: 100))
    }
}
