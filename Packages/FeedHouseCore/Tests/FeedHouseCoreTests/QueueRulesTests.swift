import XCTest
@testable import FeedHouseCore

final class QueueRulesTests: XCTestCase {
    private let feed = FeedID(rawValue: "feed")
    private var a: EpisodeID { EpisodeID(feedID: feed, guid: "a") }
    private var b: EpisodeID { EpisodeID(feedID: feed, guid: "b") }
    private var c: EpisodeID { EpisodeID(feedID: feed, guid: "c") }
    private var d: EpisodeID { EpisodeID(feedID: feed, guid: "d") }
    private var e: EpisodeID { EpisodeID(feedID: feed, guid: "e") }

    func testPlayNextPutsItemFirstAndDropsDuplicatesAndCurrent() {
        let playNext = QueueRules.playNext(d, in: QueueState(current: a, upcoming: [b, c, b, a]))
        XCTAssertEqual(playNext, QueueState(current: a, upcoming: [d, b, c]))
    }

    func testAppendAddsToEndOnlyWhenNotAlreadyQueuedOrCurrent() {
        let state = QueueState(current: a, upcoming: [d, b, c])
        let appended = QueueRules.append(e, in: state)
        XCTAssertEqual(appended.upcoming, [d, b, c, e])
        XCTAssertEqual(QueueRules.append(e, in: appended), appended)
        XCTAssertEqual(QueueRules.append(a, in: appended), appended)
    }

    func testSelectCurrentReplacesCurrentAndRemovesItFromUpcoming() {
        let selected = QueueRules.selectCurrent(c, in: QueueState(current: a, upcoming: [d, b, c, e]))
        XCTAssertEqual(selected, QueueState(current: c, upcoming: [d, b, e]))
    }

    func testMoveReordersUpcoming() {
        let moved = QueueRules.move(from: 1, to: 0, in: QueueState(current: c, upcoming: [d, b, e]))
        XCTAssertEqual(moved, QueueState(current: c, upcoming: [b, d, e]))
    }

    func testRemoveDropsItemFromUpcoming() {
        let state = QueueState(current: c, upcoming: [b, d, e])
        XCTAssertEqual(QueueRules.remove(b, from: state), QueueState(current: c, upcoming: [d, e]))
    }

    func testClearKeepsCurrentItem() {
        XCTAssertEqual(QueueRules.clear(in: QueueState(current: c, upcoming: [b, d, e])), QueueState(current: c))
    }

    func testSelectingQueuedItemKeepsInterruptedCurrentBeforeRemainingQueue() {
        let feed = FeedID(rawValue: "feed")
        let a = EpisodeID(feedID: feed, guid: "a")
        let b = EpisodeID(feedID: feed, guid: "b")
        let c = EpisodeID(feedID: feed, guid: "c")
        let selected = QueueRules.selectQueued(c, in: QueueState(current: a, upcoming: [b, c]))
        XCTAssertEqual(selected, QueueState(current: c, upcoming: [a, b]))
        XCTAssertEqual(
            QueueRules.selectQueued(c, in: QueueState(upcoming: [b, c])),
            QueueState(current: c, upcoming: [b])
        )
        XCTAssertEqual(
            QueueRules.selectCurrent(c, in: QueueState(current: a, upcoming: [b, c])),
            QueueState(current: c, upcoming: [b])
        )
    }

    func testCompletionAdvancesOnceAndStopsAtEnd() {
        let feed = FeedID(rawValue: "feed")
        let a = EpisodeID(feedID: feed, guid: "a")
        let b = EpisodeID(feedID: feed, guid: "b")
        let c = EpisodeID(feedID: feed, guid: "c")
        let state = QueueState(current: a, upcoming: [b, c])

        XCTAssertEqual(
            QueueRules.complete(b, in: state),
            state,
            "A stale completion must not advance the queue."
        )

        // QueueRules is called only for an actual end, even without a duration.
        let advanced = QueueRules.complete(a, in: state)
        XCTAssertEqual(advanced, QueueState(current: b, upcoming: [c]))
        XCTAssertEqual(QueueRules.complete(a, in: advanced), advanced)

        let last = QueueRules.complete(b, in: QueueState(current: b))
        XCTAssertEqual(last, QueueState<EpisodeID>())
    }
}
