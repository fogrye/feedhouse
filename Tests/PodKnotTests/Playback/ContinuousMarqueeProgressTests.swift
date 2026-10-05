import XCTest
@testable import PodKnot

final class ContinuousMarqueeProgressTests: XCTestCase {
    func testDelayCountsDownBeforeTheTitleMoves() {
        let progress = ContinuousMarqueeProgress(delay: 2, fraction: 0)

        XCTAssertEqual(progress.advanced(by: 0.5, cycleDuration: 10), .init(delay: 1.5, fraction: 0))
        XCTAssertEqual(progress.advanced(by: 4, cycleDuration: 10), .init(delay: 0, fraction: 0.2))
    }

    func testPositionWrapsAndKeepsItsPlaceAcrossCycleLengths() {
        // A mini title frozen 90% through hands the same place to the longer expanded cycle.
        let frozen = ContinuousMarqueeProgress(delay: 0, fraction: 0.9)

        XCTAssertEqual(frozen.advanced(by: 0, cycleDuration: 30), frozen)
        XCTAssertEqual(frozen.advanced(by: 3, cycleDuration: 15).fraction, 0.1, accuracy: 1e-9)
    }
}
