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

    /// Play On pauses the iPhone with `.pause`, never the toggle: the Watch activating its output can take Bluetooth
    /// headphones from the iPhone, which pauses itself, and a toggle arriving after that resumed it (device run).
    func testPauseLeavesAnAlreadyPausedPhonePausedAndPausesAPlayingOne() async throws {
        let library = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/pause.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Pause",
            episodes: [Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!,
                               duration: 600)]
        ))
        let controller = PlaybackController(library: library, engine: ManualPlaybackEngine())
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let phone = PhoneCompanion(library: library, player: proxy, controller: controller)
        _ = await phone.execute(.select(EpisodeID(feedID: outcome.feedID, guid: "a")))
        XCTAssertTrue([.loading, .buffering, .playing].contains(proxy.playback.state))

        let paused = await phone.execute(.pause)
        XCTAssertNil(paused.error)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(paused.snapshot?.isPlaying, false)

        // The iPhone already paused itself (its headphones went to the Watch): a second pause keeps it paused.
        let again = await phone.execute(.pause)
        XCTAssertNil(again.error)
        XCTAssertEqual(proxy.playback.state, .paused)
        XCTAssertEqual(again.snapshot?.isPlaying, false)
    }

    /// The Watch gives way, and stops being the chosen route, only to an iPhone that plays after the Watch's last
    /// use. Stale copies, the Watch's own stamp, an iPhone that only queued or paused, and a snapshot a newer one
    /// replaced never count, and neither does the copy the Watch already took.
    func testWatchGivesWayOnlyToAnIPhoneThatStartedPlayingAfterItsLastUse() throws {
        let replica = CompanionSessionReplica(defaultsKey: nil, initialChangedAt: .distantPast)
        let start = Date(timeIntervalSince1970: 1_000)
        let holdsAll: (EpisodeID) -> Bool = { _ in true }
        _ = replica.observe(local("a", ["b"]), used: false, holds: holdsAll, at: start)
        // Play On moved playback to the Watch: it plays "a", the newest use of the session.
        let watchPlayed = try XCTUnwrap(replica.observe(local("a", ["b"]), used: true, holds: holdsAll,
                                                        at: start.addingTimeInterval(10)))

        func reported(_ session: CompanionPlaybackSession, _ state: CompanionPlaybackState) -> CompanionRemoteSnapshot {
            var phone = snapshot(0, state)
            phone.session = session
            return phone
        }
        func phoneSession(_ current: String, _ queue: [String], at seconds: TimeInterval) -> CompanionPlaybackSession {
            CompanionPlaybackSession(episodeID: id(current), queue: queue.map(id), changedAt: start.addingTimeInterval(seconds))
        }

        // A playing iPhone's older copy, repeated by every snapshot, and the Watch's own stamp: the Watch keeps its own.
        let stale = phoneSession("c", [], at: 5)
        XCTAssertFalse(replica.isPlayedByPhone(stale, remote: reported(stale, .playing)))
        XCTAssertFalse(replica.isPlayedByPhone(watchPlayed, remote: reported(watchPlayed, .playing)))

        // Newer, but the iPhone only reordered Up Next and sits paused.
        let queued = phoneSession("a", ["d"], at: 20)
        XCTAssertFalse(replica.isPlayedByPhone(queued, remote: reported(queued, .paused)))

        // The listener started "c" on the iPhone after the Watch played.
        let started = phoneSession("c", ["b"], at: 30)
        XCTAssertTrue(replica.isPlayedByPhone(started, remote: reported(started, .playing)))
        XCTAssertFalse(replica.isPlayedByPhone(started, remote: nil))
        // A newer snapshot replaced that one (the iPhone paused since); it is judged by its own stamp and state.
        XCTAssertFalse(replica.isPlayedByPhone(started, remote: reported(phoneSession("c", ["b"], at: 40), .paused)))

        // Once the Watch took that copy, snapshots repeating it are no new start, and a later use of the Watch
        // beats the iPhone's copy again.
        replica.adopted(started, local: local("c", ["b"]))
        XCTAssertFalse(replica.isPlayedByPhone(started, remote: reported(started, .playing)))
        let watchAgain = try XCTUnwrap(replica.observe(local("c", ["b"]), used: true, holds: holdsAll,
                                                       at: start.addingTimeInterval(50)))
        XCTAssertGreaterThan(watchAgain.changedAt, started.changedAt)
        XCTAssertFalse(replica.isPlayedByPhone(started, remote: reported(started, .playing)))
    }

    private let clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(
        _ position: TimeInterval, _ state: CompanionPlaybackState, after seconds: TimeInterval = 0,
        rate: Double = 1, title: String = "Episode"
    ) -> CompanionRemoteSnapshot {
        CompanionRemoteSnapshot(
            episodeID: id("a"), title: title, podcastTitle: "Show", position: position, duration: 3_600,
            isPlaying: state == .playing, state: state, queue: [], rate: rate,
            capturedAt: clock.addingTimeInterval(seconds)
        )
    }

    /// The Watch advances a playing snapshot with its own clock, so the iPhone sends again only for a seek, a
    /// stall or drift past 2 s.
    func testPlayingPhonePublishesOnlyWhenThePositionLeavesTheWatchsExtrapolation() {
        let last = snapshot(100, .playing, rate: 1.5)
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(100, .playing), after: nil))
        // A minute of steady playback at 1.5×, then drift under the tolerance.
        XCTAssertFalse(PhoneCompanion.shouldPublish(snapshot(190, .playing, after: 60, rate: 1.5), after: last))
        XCTAssertFalse(PhoneCompanion.shouldPublish(snapshot(191.5, .playing, after: 60, rate: 1.5), after: last))
        // A seek forward or back, and a stall (the clock stopped while the state stayed playing).
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(400, .playing, after: 60, rate: 1.5), after: last))
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(40, .playing, after: 60, rate: 1.5), after: last))
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(100, .playing, after: 60, rate: 1.5), after: last))
    }

    func testPausedPhonePublishesNothingUntilItsPositionMoves() {
        let last = snapshot(100, .paused)
        XCTAssertFalse(PhoneCompanion.shouldPublish(snapshot(100, .paused, after: 600), after: last))
        XCTAssertFalse(PhoneCompanion.shouldPublish(snapshot(101, .paused, after: 600), after: last))
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(130, .paused, after: 600), after: last))
    }

    func testStructuralChangesPublishButListeningCheckpointsDoNot() {
        let last = snapshot(100, .playing)
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(101, .paused, after: 1), after: last))
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(101, .playing, after: 1, rate: 2), after: last))
        XCTAssertTrue(PhoneCompanion.shouldPublish(snapshot(101, .playing, after: 1, title: "Next"), after: last))
        var digest = snapshot(101, .playing, after: 1)
        digest.catalogDigest = "abc"
        XCTAssertTrue(PhoneCompanion.shouldPublish(digest, after: last))

        // The session's listening state moves with every periodic checkpoint.
        var before = snapshot(100, .playing)
        before.session = CompanionPlaybackSession(episodeID: id("a"), queue: [], changedAt: clock)
        var after = snapshot(160, .playing, after: 60)
        after.session = CompanionPlaybackSession(
            episodeID: id("a"), queue: [], changedAt: clock,
            listening: ListeningState(passID: UUID(), position: 160, furthestPosition: 160, updatedAt: clock)
        )
        XCTAssertFalse(PhoneCompanion.shouldPublish(after, after: before))
        after.session?.changedAt = clock.addingTimeInterval(30)
        XCTAssertTrue(PhoneCompanion.shouldPublish(after, after: before))
    }
}
