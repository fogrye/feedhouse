import XCTest
@testable import FeedHouse

final class ByteRangesTests: XCTestCase {
    func testInsertMergesOverlappingAndTouchingRanges() {
        var ranges = ByteRanges()
        ranges.insert(50..<60)
        ranges.insert(0..<10)
        ranges.insert(10..<20)
        ranges.insert(55..<70)
        ranges.insert(30..<40)
        XCTAssertEqual(ranges.ranges, [0..<20, 30..<40, 50..<70])

        ranges.insert(15..<52)
        XCTAssertEqual(ranges.ranges, [0..<70])
        XCTAssertEqual(ranges.byteCount, 70)
    }

    func testGapsStartAtTheOffsetAndStopAtTheNextHeldBytes() {
        var ranges = ByteRanges()
        ranges.insert(0..<10)
        ranges.insert(40..<60)

        XCTAssertEqual(ranges.firstGap(in: 0..<100, from: 0), 10..<40)
        XCTAssertEqual(ranges.firstGap(in: 0..<100, from: 45), 60..<100)
        XCTAssertEqual(ranges.firstGap(in: 0..<100, from: 20), 20..<40)
        XCTAssertEqual(ranges.firstGap(in: 0..<50, from: 45), nil)
        XCTAssertEqual(ranges.firstGap(in: 0..<30, from: 0), 10..<30)
        XCTAssertEqual(ranges.contiguousLength(from: 45), 15)
        XCTAssertEqual(ranges.contiguousLength(from: 10), 0)
        XCTAssertTrue(ranges.contains(42..<60))
        XCTAssertFalse(ranges.contains(5..<15))
    }

    func testTruncateDropsBytesPastAShortenedFile() {
        var ranges = ByteRanges()
        ranges.insert(0..<10)
        ranges.insert(40..<60)
        ranges.truncate(to: 50)
        XCTAssertEqual(ranges.ranges, [0..<10, 40..<50])
        ranges.truncate(to: 5)
        XCTAssertEqual(ranges.ranges, [0..<5])
    }
}
