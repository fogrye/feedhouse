import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// The playback session the iPhone and the Watch share: which copy wins, what each device sends, and how the
/// iPhone takes the Watch's.
@MainActor
final class CompanionSessionTests: XCTestCase {
    private static let phoneSessionKey = "FeedHouse.phone.companion.session"
    private let feed = FeedID(rawValue: "feed")
    private func id(_ guid: String) -> EpisodeID { EpisodeID(feedID: feed, guid: guid) }
    private func local(_ current: String?, _ queue: [String]) -> CompanionSessionReplica.Local {
        CompanionSessionReplica.Local(episodeID: current.map(id), queue: queue.map(id))
    }

    override func setUp() async throws {
        UserDefaults.standard.removeObject(forKey: Self.phoneSessionKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: Self.phoneSessionKey)
    }

    func testMergedQueueKeepsEpisodesTheDeviceLacksAfterTheEpisodeTheyFollowed() {
        let held: Set<EpisodeID> = [id("b"), id("c"), id("e")]
        // "b" started from Up Next; "a" and "d" aren't on this device.
        XCTAssertEqual(
            CompanionSessionRules.mergedQueue(
                canonical: ["a", "b", "c", "d"].map(id), local: ["c"].map(id), holds: held.contains
            ),
            ["a", "c", "d"].map(id)
        )
        // Reordered here: "d" stays behind "b", wherever "b" went; a new "e" keeps its place.
        XCTAssertEqual(
            CompanionSessionRules.mergedQueue(
                canonical: ["b", "d", "c"].map(id), local: ["c", "b", "e"].map(id), holds: held.contains
            ),
            ["c", "b", "d", "e"].map(id)
        )
    }

    func testReplicaSendsOnlyTheListenersChangesAndUsesNeverAnAdoptedSession() throws {
        let replica = CompanionSessionReplica(defaultsKey: nil, initialChangedAt: .distantPast)
        let start = Date(timeIntervalSince1970: 1_000)
        let holdsAll: (EpisodeID) -> Bool = { _ in true }

        XCTAssertNil(replica.observe(local("a", ["b", "c"]), used: false, holds: holdsAll, at: start))
        XCTAssertEqual(replica.session?.changedAt, .distantPast)
        XCTAssertNil(replica.observe(local("a", ["a", "b", "c"]), used: false, holds: holdsAll, at: start))

        let played = try XCTUnwrap(replica.observe(local("a", ["b", "c"]), used: true, holds: holdsAll,
                                                   at: start.addingTimeInterval(10)))
        XCTAssertEqual(played.changedAt, start.addingTimeInterval(10))
        XCTAssertEqual(played.queue, ["b", "c"].map(id))

        let phone = CompanionPlaybackSession(episodeID: id("c"), queue: [id("d")], changedAt: start.addingTimeInterval(20))
        XCTAssertTrue(replica.isNewer(phone))
        replica.adopted(phone, local: local("c", ["d"]))
        XCTAssertFalse(replica.isNewer(phone))
        XCTAssertNil(replica.observe(local("c", ["d"]), used: false, holds: holdsAll, at: start.addingTimeInterval(21)))

        // This device's clock runs behind the iPhone's; its change must still win.
        let changed = try XCTUnwrap(replica.observe(local("d", []), used: false, holds: holdsAll,
                                                    at: start.addingTimeInterval(5)))
        XCTAssertEqual(changed.episodeID, id("d"))
        XCTAssertGreaterThan(changed.changedAt, phone.changedAt)
        XCTAssertFalse(replica.isNewer(phone))
    }

    func testRelaunchKeepsTheSessionAndOnlySetsABaseline() throws {
        let key = "FeedHouse.tests.companion.session.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let start = Date(timeIntervalSince1970: 1_000)
        let before = CompanionSessionReplica(defaultsKey: key, initialChangedAt: .distantPast)
        _ = before.observe(local("a", []), used: false, holds: { _ in true }, at: start)
        let used = try XCTUnwrap(before.observe(local("a", []), used: true, holds: { _ in true }, at: start))

        let relaunched = CompanionSessionReplica(defaultsKey: key, initialChangedAt: .distantPast)
        XCTAssertEqual(relaunched.session, used)
        // Whatever the player restored is the baseline, not a change to send over a newer session elsewhere.
        XCTAssertNil(relaunched.observe(local("b", []), used: false, holds: { _ in true }, at: start.addingTimeInterval(60)))
        XCTAssertEqual(relaunched.session, used)
    }

    func testPhoneTakesTheWatchsNewerSessionOnlyWhileItsPlayerIsStopped() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/shared.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Shared",
            episodes: ["a", "b", "c", "d"].map {
                Episode(guid: $0, title: $0.uppercased(), enclosureURL: URL(string: "https://example.com/\($0).mp3")!,
                        duration: 600)
            }
        ))
        func episode(_ guid: String) -> EpisodeID { EpisodeID(feedID: outcome.feedID, guid: guid) }
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: library, engine: engine)
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)
        _ = await phone.execute(.select(episode("a")))
        let paused = await phone.execute(.togglePlayPause)
        let phoneSession = try XCTUnwrap(paused.snapshot?.session)
        XCTAssertEqual(phoneSession.episodeID, episode("a"))

        // The Watch played "c" to 4:10 after the iPhone paused, with "d" then "b" up next.
        let passID = try XCTUnwrap(library.episode(id: episode("c"))).listening.passID
        let played = phoneSession.changedAt.addingTimeInterval(60)
        let watch = CompanionPlaybackSession(
            episodeID: episode("c"), queue: [episode("d"), episode("b")], changedAt: played,
            listening: ListeningState(passID: passID, position: 250, furthestPosition: 250, updatedAt: played)
        )
        await phone.receive(watch)
        XCTAssertEqual(proxy.playback.identity?.episodeID, episode("c"))
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(proxy.queue.map(\.episodeID), [episode("d"), episode("b")])
        XCTAssertEqual(controller.projection.clock.position, 250)

        // The same session again with a later listening state, as a later packet can repeat a session's stamp: the
        // position follows, though the session isn't newer.
        var replied = watch
        replied.listening = ListeningState(passID: passID, position: 280, furthestPosition: 280,
                                           updatedAt: played.addingTimeInterval(1))
        await phone.receive(replied)
        XCTAssertEqual(controller.projection.clock.position, 280)

        // An older session from the Watch changes nothing.
        await phone.receive(CompanionPlaybackSession(episodeID: episode("a"), queue: [], changedAt: phoneSession.changedAt))
        XCTAssertEqual(proxy.playback.identity?.episodeID, episode("c"))

        // Playing here makes the iPhone's session the newest, and a playing iPhone keeps its own.
        let resumed = await phone.execute(.togglePlayPause)
        XCTAssertGreaterThan(try XCTUnwrap(resumed.snapshot?.session?.changedAt), played)
        await phone.receive(CompanionPlaybackSession(
            episodeID: episode("a"), queue: [], changedAt: played.addingTimeInterval(3_600)
        ))
        XCTAssertEqual(proxy.playback.identity?.episodeID, episode("c"))
        XCTAssertEqual(proxy.queue.map(\.episodeID), [episode("d"), episode("b")])
    }
}
