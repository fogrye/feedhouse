import XCTest
@testable import PodKnot

final class GPodderReconcilerTests: XCTestCase {
    func testLatestRemoteActionWinsByTimestampAndIgnoresOtherDomains() {
        let older = action(timestamp: 10, position: 90)
        let newer = action(timestamp: 11, position: 1)
        let result = GPodderReconciler.latestServerActions([newer, action(timestamp: 99, action: "download"), older])
        XCTAssertEqual(result, [newer])
    }

    func testTimestampTiePrefersCompletionThenPosition() {
        let partial = action(timestamp: 10, position: 100, total: 200)
        let complete = action(timestamp: 10, position: 200, total: 200)
        XCTAssertEqual(GPodderReconciler.latestServerActions([partial, complete]), [complete])

        let shorter = action(timestamp: 10, position: 50)
        let longer = action(timestamp: 10, position: 60)
        XCTAssertEqual(GPodderReconciler.latestServerActions([shorter, longer]), [longer])
    }

    func testTimestampTieUsesStableIdentifier() {
        let first = action(timestamp: 10, episode: "https://cdn.test/episode.mp3", device: "z")
        let second = action(timestamp: 10, episode: "https://cdn.test/episode.mp3", device: "a")
        let expected = [first, second].min { stableID($0) < stableID($1) }!
        XCTAssertEqual(GPodderReconciler.latestServerActions([second, first]), [expected])
        XCTAssertEqual(GPodderReconciler.latestServerActions([first, second]), [expected])
    }

    func testIdentityNormalizesPodcastAndUsesGuidOrEnclosure() {
        let guidA = action(podcast: "HTTPS://Example.com/feed.xml/", guid: " guid ", episode: "https://cdn.test/a.mp3")
        let guidB = action(timestamp: 20, podcast: "https://example.com/feed.xml",
                           guid: "guid", episode: "https://cdn.test/b.mp3")
        XCTAssertEqual(GPodderReconciler.identity(for: guidA), GPodderReconciler.identity(for: guidB))

        let enclosureA = action(guid: nil, episode: "HTTPS://cdn.test/a.mp3")
        let enclosureB = action(timestamp: 20, guid: nil, episode: "https://cdn.test/a.mp3")
        XCTAssertEqual(GPodderReconciler.identity(for: enclosureA), GPodderReconciler.identity(for: enclosureB))
    }

    func testNormalizedCollisionsKeepWinnersAndIdentityOrderAcrossInputOrders() {
        let guidTieA = action(timestamp: 10, guid: " guid ", device: "z")
        let guidTieB = action(timestamp: 10, guid: "guid", device: "a")
        let guidWinner = stableID(guidTieA) < stableID(guidTieB) ? guidTieA : guidTieB
        let enclosureOld = action(timestamp: 5, guid: nil, episode: "HTTPS://cdn.test/a.mp3")
        let enclosureNew = action(timestamp: 6, guid: nil, episode: "https://cdn.test/a.mp3")
        let anotherGuid = action(guid: "zzz")
        let actions = [anotherGuid, guidTieB, enclosureOld, guidTieA, enclosureNew]
        let expected = [enclosureNew, guidWinner, anotherGuid]

        XCTAssertEqual(GPodderReconciler.latestServerActions(actions), expected)
        XCTAssertEqual(GPodderReconciler.latestServerActions(Array(actions.reversed())), expected)
    }

    private func action(
        timestamp: Int = 1,
        podcast: String = "https://example.com/feed.xml",
        guid: String? = "guid",
        episode: String = "https://cdn.test/episode.mp3",
        action: String = "play",
        position: Int? = nil,
        started: Int? = nil,
        total: Int? = nil,
        device: String? = nil
    ) -> GPodderEpisodeAction {
        GPodderEpisodeAction(podcast: podcast, episode: episode, guid: guid, action: action,
                             timestamp: timestamp, position: position, started: started,
                             total: total, device: device)
    }

    private func stableID(_ action: GPodderEpisodeAction) -> String {
        [action.podcast, action.guid ?? "", action.episode, action.action,
         String(action.position ?? 0), String(action.started ?? 0), String(action.total ?? 0),
         action.device ?? ""].joined(separator: "\u{1F}")
    }
}
