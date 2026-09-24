import XCTest
@testable import PodKnotCore

final class QueueRulesTests: XCTestCase {
    func testPlayNextRemoveMoveClearAndCurrentItemInvariants() {
        let feed = FeedID(rawValue: "feed")
        let a = EpisodeID(feedID: feed, guid: "a")
        let b = EpisodeID(feedID: feed, guid: "b")
        let c = EpisodeID(feedID: feed, guid: "c")
        let d = EpisodeID(feedID: feed, guid: "d")
        let e = EpisodeID(feedID: feed, guid: "e")
        let state = QueueState(current: a, upcoming: [b, c, b, a])

        let playNext = QueueRules.playNext(d, in: state)
        XCTAssertEqual(playNext.current, a)
        XCTAssertEqual(playNext.upcoming, [d, b, c])

        let appended = QueueRules.append(e, in: playNext)
        XCTAssertEqual(appended.upcoming, [d, b, c, e])
        XCTAssertEqual(QueueRules.append(e, in: appended), appended)
        XCTAssertEqual(QueueRules.append(a, in: appended), appended)

        let selected = QueueRules.selectCurrent(c, in: appended)
        XCTAssertEqual(selected.current, c)
        XCTAssertEqual(selected.upcoming, [d, b, e])

        let moved = QueueRules.move(from: 1, to: 0, in: selected)
        XCTAssertEqual(moved.upcoming, [b, d, e])
        XCTAssertEqual(QueueRules.remove(b, from: moved).upcoming, [d, e])
        XCTAssertEqual(QueueRules.clear(in: moved), QueueState(current: c))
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
            QueueRules.complete(b, position: 100, duration: 100, in: state),
            state,
            "A stale completion must not advance the queue."
        )
        XCTAssertEqual(
            QueueRules.complete(a, position: 0, duration: 0, in: state),
            state,
            "A zero-duration completion must not advance the queue."
        )

        let advanced = QueueRules.complete(a, position: 95, duration: 100, in: state)
        XCTAssertEqual(advanced, QueueState(current: b, upcoming: [c]))
        XCTAssertEqual(QueueRules.complete(a, position: 100, duration: 100, in: advanced), advanced)

        let last = QueueRules.complete(b, position: 100, duration: 100, in: QueueState(current: b))
        XCTAssertEqual(last, QueueState<EpisodeID>())
    }
}
