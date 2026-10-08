import Foundation
import XCTest
@testable import FeedHouseCore

final class ListeningRulesTests: XCTestCase {
    private let pass = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let start = Date(timeIntervalSince1970: 1_000)

    private func event(
        _ fingerprint: String,
        at seconds: TimeInterval? = 1_100,
        server: TimeInterval? = 1_100,
        action: ListeningAction = .play,
        position: TimeInterval? = nil,
        started: TimeInterval? = nil,
        total: TimeInterval? = nil
    ) -> ListeningEvent {
        ListeningEvent(
            fingerprint: fingerprint,
            timestamp: seconds.map(Date.init(timeIntervalSince1970:)),
            responseServerTime: server.map(Date.init(timeIntervalSince1970:)),
            action: action, position: position, started: started, total: total
        )
    }

    func testPreciseCheckpointSeekAndUnknownDurationCompletion() {
        let original = ListeningState(passID: pass, passStartedAt: start)
        let first = ListeningRules.checkpoint(original, position: 61, duration: nil, at: start.addingTimeInterval(61))
        let second = ListeningRules.checkpoint(first, position: 89, duration: nil, at: start.addingTimeInterval(89))
        XCTAssertEqual(second.position, 89)
        XCTAssertEqual(second.furthestPosition, 89)
        XCTAssertFalse(second.isPlayed)
        let sought = ListeningRules.seek(second, position: 20, duration: 100, at: start.addingTimeInterval(90))
        XCTAssertEqual(sought.position, 20)
        XCTAssertEqual(sought.furthestPosition, 89)
        XCTAssertEqual(ListeningRules.checkpoint(sought, position: 18, duration: nil, at: start.addingTimeInterval(91)).position, 20)
        let ended = ListeningRules.checkpoint(sought, position: 25, duration: nil, at: start.addingTimeInterval(92), ended: true)
        XCTAssertTrue(ended.isPlayed)
        XCTAssertEqual(ended.completedAt, start.addingTimeInterval(92))
        XCTAssertEqual(ended.position, 25)
        XCTAssertTrue(ended.isListened)
    }

    func testKnownEngineDurationClampsResumeWithoutDiscardingRemoteHighWater() {
        let state = ListeningState(passID: pass, passStartedAt: start, position: 300, furthestPosition: 300)
        let clamped = ListeningRules.checkpoint(state, position: 140, duration: 180, at: start)
        XCTAssertEqual(clamped.position, 180)
        XCTAssertEqual(clamped.furthestPosition, 300)
    }

    func testRemoteHigherProgressSurvivesRunningEngineButNewerUserSeekWinsResume() {
        let local = ListeningRules.checkpoint(
            ListeningState(passID: pass, passStartedAt: start),
            position: 240, duration: nil, at: start.addingTimeInterval(50)
        )
        let merged = ListeningRules.remote(local, event: event("high", position: 300), head: nil).state
        XCTAssertEqual(merged.position, 300)
        XCTAssertEqual(merged.furthestPosition, 300)
        let engine = ListeningRules.checkpoint(merged, position: 250, duration: nil, at: start.addingTimeInterval(110))
        XCTAssertEqual(engine.position, 300)
        let sought = ListeningRules.seek(engine, position: 120, duration: 600, at: start.addingTimeInterval(120))
        let olderRemote = ListeningRules.remote(sought, event: event("higher", at: 1_115, position: 350), head: nil).state
        XCTAssertEqual(olderRemote.position, 120)
        XCTAssertEqual(olderRemote.furthestPosition, 350)
    }

    func testExplicitCompletionUnknownDurationAndResetStartFreshPassAtZero() {
        let state = ListeningState(passID: pass, position: 0)
        let played = ListeningRules.setPlayed(state, isPlayed: true, at: start)
        XCTAssertTrue(played.isPlayed)
        XCTAssertEqual(played.position, 0)
        XCTAssertEqual(ListeningRules.checkpoint(played, position: 1, duration: nil, at: start.addingTimeInterval(1)).isPlayed, true)
        let replacement = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let reset = ListeningRules.setPlayed(played, isPlayed: false, at: start.addingTimeInterval(2), newPassID: replacement)
        XCTAssertEqual(reset.passID, replacement)
        XCTAssertFalse(reset.isPlayed)
        XCTAssertEqual(reset.position, 0)
        XCTAssertEqual(reset.furthestPosition, 0)
        XCTAssertFalse(reset.isListened)
    }

    func testNewerRemoteRestartAndDuplicateOldAndEqualEventsCannotRestartAgain() {
        let old = ListeningRules.setPlayed(ListeningState(passID: pass, passStartedAt: start), isPlayed: true, at: start)
        let new = event("restart", action: .new)
        let restarted = ListeningRules.remote(old, event: new, head: nil)
        XCTAssertTrue(restarted.didStartPass)
        XCTAssertFalse(restarted.state.isPlayed)
        XCTAssertNotEqual(restarted.state.passID, pass)
        XCTAssertEqual(ListeningRules.remote(restarted.state, event: new, head: restarted.head).state, restarted.state)
        XCTAssertFalse(ListeningRules.remote(restarted.state, event: event("equal", action: .new), head: restarted.head).didStartPass)
        XCTAssertFalse(ListeningRules.remote(restarted.state, event: event("old", at: 1_099, action: .new), head: restarted.head).didStartPass)
        XCTAssertFalse(ListeningRules.remote(restarted.state, event: event("skew", at: 2_000, action: .new), head: restarted.head).didStartPass)
        XCTAssertFalse(ListeningRules.remote(restarted.state, event: event("no-clock", at: 1_200, server: nil, action: .new), head: restarted.head).didStartPass)
        XCTAssertFalse(ListeningRules.remote(restarted.state, event: event("no-time", at: nil, action: .new), head: restarted.head).didStartPass)
    }

    func testSameTimeResetThenProgressThenCompletionIsIndependentOfServerArrayOrder() {
        let initial = ListeningState(passID: pass, passStartedAt: start, position: 400, furthestPosition: 400,
                                     isPlayed: true, completedAt: start, updatedAt: start)
        let events = [
            event("complete", position: 95, total: 100),
            event("partial", position: 40, total: 100),
            event("reset", action: .new),
        ]
        let forward = ListeningRules.remote(initial, events: events, head: nil)
        let backward = ListeningRules.remote(initial, events: Array(events.reversed()), head: nil)
        XCTAssertEqual(forward, backward)
        XCTAssertTrue(forward.didStartPass)
        XCTAssertEqual(forward.state.position, 95)
        XCTAssertEqual(forward.state.furthestPosition, 95)
        XCTAssertTrue(forward.state.isPlayed)
    }

    func testBarePlayCannotCompleteAndInvalidPlaybackDoesNotMutateState() {
        let initial = ListeningState(passID: pass, passStartedAt: start, position: 25, furthestPosition: 25)
        XCTAssertFalse(ListeningRules.remote(initial, event: event("bare", total: 100), head: nil).state.isPlayed)
        XCTAssertFalse(ListeningRules.remote(initial, event: event("missing", position: -1, total: 100), head: nil).state.isPlayed)
        for invalid in [-2.0, .infinity, .nan] {
            let result = ListeningRules.remote(initial, event: event("invalid", position: invalid, total: 100), head: nil)
            XCTAssertEqual(result.state, initial)
            XCTAssertNil(result.head)
        }
        let valid = ListeningRules.remote(initial, event: event("complete", position: 95, total: 100), head: nil)
        XCTAssertTrue(valid.state.isPlayed)
        XCTAssertEqual(valid.state.position, 95)
    }

    func testExplicitZeroDiffersFromMissingAndPlayedEpisodeRestartWithStartedZero() {
        let completed = ListeningRules.setPlayed(
            ListeningState(passID: pass, passStartedAt: start, position: 500, furthestPosition: 500),
            isPlayed: true, at: start
        )
        let missing = ListeningRules.remote(completed, event: event("missing", position: nil), head: nil)
        XCTAssertFalse(missing.didStartPass)
        let legacyMissing = ListeningRules.remote(completed, event: event("legacy", position: -1), head: nil)
        XCTAssertFalse(legacyMissing.didStartPass)
        let zero = ListeningRules.remote(completed, event: event("zero", position: 0), head: nil)
        XCTAssertTrue(zero.didStartPass)
        XCTAssertEqual(zero.state.position, 0)
        let replay = ListeningRules.remote(completed, event: event("replay", position: 12, started: 0, total: 100), head: nil)
        XCTAssertTrue(replay.didStartPass)
        XCTAssertEqual(replay.state.position, 12)
        XCTAssertFalse(replay.state.isPlayed)
    }

    func testUntimestampedAndSkewedActionsAddEvidenceButCannotReset() {
        let previous = ListeningState(passID: pass, passStartedAt: start, position: 50, furthestPosition: 50)
        let untimed = ListeningRules.remote(previous, event: event("untimed", at: nil, server: nil, position: 75), head: nil)
        XCTAssertEqual(untimed.state.position, 75)
        XCTAssertFalse(untimed.didStartPass)
        let skewed = ListeningRules.remote(previous, event: event("skew", at: 2_000, server: 1_100, position: 85), head: nil)
        XCTAssertEqual(skewed.state.furthestPosition, 85)
        XCTAssertFalse(skewed.didStartPass)
        let barred = ListeningEvent(
            fingerprint: "barred", timestamp: Date(timeIntervalSince1970: 1_200),
            responseServerTime: Date(timeIntervalSince1970: 1_200), action: .new,
            resetEligible: false
        )
        XCTAssertFalse(ListeningRules.remote(previous, event: barred, head: nil).didStartPass)
    }

    func testFuturePlayAddsProgressWithoutBlockingLaterTrustedReset() {
        let initial = ListeningState(passID: pass, passStartedAt: start, position: 20, furthestPosition: 20)
        let future = ListeningRules.remote(initial, event: event("future", at: 10_000, server: 1_100, position: 85), head: nil)
        XCTAssertEqual(future.state.position, 85)
        XCTAssertNil(future.state.updatedAt)
        XCTAssertNil(future.head)

        let reset = ListeningRules.remote(future.state, event: event("reset", at: 1_200, server: 1_200, action: .new), head: future.head)
        XCTAssertTrue(reset.didStartPass)
        XCTAssertEqual(reset.state.position, 0)
        XCTAssertEqual(reset.state.updatedAt, Date(timeIntervalSince1970: 1_200))
    }

    func testEqualTimeRemoteComparatorOrdersResetBeforeProgressBeforeCompletion() {
        let reset = event("reset", action: .new)
        let partial = event("partial", position: 20, total: 100)
        let completed = event("complete", position: 95, total: 100)
        let order = [completed, partial, reset].sorted(by: ListeningRules.remoteEventPrecedes)
        XCTAssertEqual(order.map(\.fingerprint), ["reset", "partial", "complete"])
    }

    func testEqualTimeLocalExplicitCompletionDefeatsRemotePartialAndReset() {
        let played = ListeningRules.setPlayed(ListeningState(passID: pass, passStartedAt: start),
                                               isPlayed: true, at: Date(timeIntervalSince1970: 1_100))
        let partial = ListeningRules.remote(played, event: event("partial", position: 20, total: 100), head: nil)
        XCTAssertTrue(partial.state.isPlayed)
        XCTAssertFalse(ListeningRules.remote(played, event: event("reset", action: .new), head: nil).didStartPass)
        XCTAssertEqual(partial.state.passID, played.passID)
    }
}
