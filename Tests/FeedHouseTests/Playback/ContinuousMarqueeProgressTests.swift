import UIKit
import XCTest
@testable import FeedHouse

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

final class ContinuousMarqueeLabelLayoutTests: XCTestCase {
    /// A relayout while the title is held mid-scroll must not move the scrolling content's origin.
    @MainActor
    func testRelayoutWhilePausedMidScrollKeepsTheTextAnchored() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 100))
        let label = ContinuousMarqueeLabel(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        window.addSubview(label)
        let key = UUID().uuidString
        func configure(paused: Bool) {
            label.configure(
                text: String(repeating: "A long episode title ", count: 6),
                font: .systemFont(ofSize: 15),
                textColor: .label,
                isScrollingEnabled: true,
                isPaused: paused,
                initialDelay: 0,
                progressKey: key,
                leadingInset: 0
            )
        }
        configure(paused: false)
        label.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        configure(paused: true)
        let content = try XCTUnwrap(label.subviews.first)
        XCTAssertLessThan(content.transform.tx, 0)

        label.frame.size.width = 140
        label.layoutIfNeeded()

        XCTAssertEqual(content.center, CGPoint(x: 70, y: 10))
    }
}
