import XCTest
@testable import FeedHouse

final class GPodderReconcilerTests: XCTestCase {

    func testMissingPlaybackAndExplicitZeroHaveDistinctStableFingerprints() throws {
        let serverTime = Date(timeIntervalSince1970: 1_700)
        let missing = try XCTUnwrap(GPodderReconciler.listeningEvent(
            for: action(timestamp: nil), responseServerTime: serverTime))
        let zero = try XCTUnwrap(GPodderReconciler.listeningEvent(
            for: action(timestamp: nil, position: 0), responseServerTime: serverTime))
        XCTAssertNil(missing.position)
        XCTAssertEqual(zero.position, 0)
        XCTAssertNotEqual(missing.fingerprint, zero.fingerprint)
        XCTAssertFalse(missing.resetEligible)
        XCTAssertFalse(zero.resetEligible)
        XCTAssertEqual(missing.fingerprint, GPodderReconciler.listeningEvent(
            for: action(timestamp: nil), responseServerTime: serverTime)?.fingerprint)
    }

    func testClockEvidenceControlsResetEligibilityAndSurvivesNormalization() throws {
        let serverTime = Date(timeIntervalSince1970: 1_700)
        let eligible = try XCTUnwrap(GPodderReconciler.listeningEvent(
            for: action(timestamp: 2_000, position: 0, started: 0), responseServerTime: serverTime))
        let skewed = try XCTUnwrap(GPodderReconciler.listeningEvent(
            for: action(timestamp: 2_001, position: 0, started: 0), responseServerTime: serverTime))
        let noClock = try XCTUnwrap(GPodderReconciler.listeningEvent(
            for: action(timestamp: 2_000, position: 0, started: 0), responseServerTime: nil))
        XCTAssertTrue(eligible.resetEligible)
        XCTAssertEqual(eligible.responseServerTime, serverTime)
        XCTAssertEqual(eligible.timestamp, Date(timeIntervalSince1970: 2_000))
        XCTAssertFalse(skewed.resetEligible)
        XCTAssertFalse(noClock.resetEligible)
    }

    func testUnsupportedActionsDoNotBecomeListeningEvents() {
        XCTAssertNil(GPodderReconciler.listeningEvent(
            for: action(action: "download", position: 120), responseServerTime: Date()))
    }

    private func action(
        timestamp: Int? = 1_700,
        podcast: String = "https://example.com/feed.xml",
        guid: String? = "guid",
        episode: String = "https://cdn.test/episode.mp3",
        action: String = "play",
        position: Int? = nil,
        started: Int? = nil
    ) -> GPodderEpisodeAction {
        GPodderEpisodeAction(podcast: podcast, episode: episode, guid: guid, action: action,
                             timestamp: timestamp, position: position, started: started, device: "phone")
    }
}
