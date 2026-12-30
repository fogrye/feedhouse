import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// The paused or empty player takes over what was listened to last on another player, over the real store. Actions
/// carry no device, as the server drops it.
final class ListeningCarryOverTests: XCTestCase {
    /// Outlives the phone: a player's last tasks can still ask for the time after a test ends.
    private final class Clock {
        var date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    }

    @MainActor
    private final class Phone {
        let app: Harness
        let generation = UUID()
        let defaults: UserDefaults
        private let clock = Clock()
        var date: Date {
            get { clock.date }
            set { clock.date = newValue }
        }
        private(set) var engine = ManualPlaybackEngine()
        private(set) var controller: PlaybackController!
        private var cursor = 1

        init(_ test: XCTestCase) async throws {
            app = try await Harness.make(test)
            // Past the episodes the harness marks played, which is this phone's own doing.
            clock.date += 3_600
            defaults = try test.makeIsolatedDefaults()
            relaunch()
            _ = try await app.store.commitSyncBaseline(
                configuration: GPodderConfiguration(
                    serverURL: URL(string: "https://sync.example.com")!, username: "user", deviceID: "phone"
                ),
                generation: generation, credentialKey: "account.\(generation.uuidString).secret",
                serverKindRaw: GPodderServerKind.standard.rawValue, actionCursorSupported: true,
                subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
                actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
                activeEpisodeID: nil, at: date
            )
        }

        func relaunch() {
            engine = ManualPlaybackEngine()
            controller = PlaybackController(library: app.store, engine: engine, now: { [clock] in clock.date },
                                            defaults: defaults)
        }

        var current: EpisodeID? { controller.currentEpisodeID }
        var position: TimeInterval { controller.projection.clock.position }

        /// Plays `episode` here to `position` and pauses.
        func listen(to episode: EpisodeID, until position: TimeInterval) async throws {
            controller.playEpisode(episode)
            engine.emitPrepared(duration: 100)
            engine.emitTime(position)
            controller.pausePlayback()
            try await controller.flushPersistence()
        }

        /// A pull that brings listening from another player, then what the sync service does after it.
        func pull(_ plays: (episode: EpisodeID, position: Int, at: Date)...) async throws {
            cursor += 1
            try await app.store.commitRemoteEpisodeActions(
                plays.map { play in
                    let slug = ["t": "tech", "n": "news", "e": "extra"][String(play.episode.guid.prefix(1))]!
                    return GPodderEpisodeAction(
                        podcast: "https://example.com/\(slug).xml",
                        episode: "https://example.com/\(play.episode.guid).mp3", guid: play.episode.guid,
                        action: "play", timestamp: Int(play.at.timeIntervalSince1970), position: play.position,
                        started: 0, total: 100
                    )
                },
                cursor: cursor, responseServerTime: date, pulledAt: date, isFullPull: false, activeEpisodeID: controller.activeEpisodeID,
                expectedGeneration: generation
            )
            await controller.carryOverListening()
        }

        /// The episodes whose listening waits to be sent, without the two the harness marked played.
        func pendingUploads() async throws -> Set<String?> {
            try await controller.flushPersistence()
            let batch = try await app.store.captureSyncBatch(
                domain: .playback, limit: 100, expectedGeneration: generation
            )
            let actions = try JSONDecoder().decode([GPodderEpisodeAction].self, from: try XCTUnwrap(batch).body)
            return Set(actions.map(\.guid)).subtracting(["t3", "n2"])
        }
    }

    @MainActor
    func testAnEmptyPlayerShowsTheNewestEpisodeWithoutOpeningOrPostingIt() async throws {
        let phone = try await Phone(self)
        let (tech, news) = (phone.app.tech[1], phone.app.news[1])
        try await phone.pull((tech, 20, phone.date - 600), (news, 40, phone.date - 60))

        XCTAssertEqual(phone.current, news)
        XCTAssertEqual(phone.position, 40)
        XCTAssertEqual(phone.controller.projection.playback.state, .paused)
        XCTAssertTrue(phone.engine.items.isEmpty, "Its audio is opened only on Play")

        phone.controller.pausePlayback()
        phone.controller.saveForBackground()
        let waiting = try await phone.pendingUploads()
        XCTAssertEqual(waiting, [], "Showing an episode isn't listening to it")

        phone.controller.resumePlayback()
        XCTAssertEqual(phone.engine.items.count, 1)
        guard case .replace(_, position: 40, rate: _, shouldPlay: true) = phone.engine.commands.last(where: {
            if case .replace = $0 { true } else { false }
        }) else { return XCTFail("Play starts where the other player stopped") }
    }

    @MainActor
    func testAPausedEpisodeGivesWayOnlyToNewerListening() async throws {
        let phone = try await Phone(self)
        let (tech, news) = (phone.app.tech[1], phone.app.news[1])
        try await phone.listen(to: tech, until: 30)

        // Older than the listening here, and the very second of it, as this phone's own action comes back.
        try await phone.pull((news, 40, phone.date - 60))
        XCTAssertEqual(phone.current, tech)
        try await phone.pull((tech, 30, phone.date))
        XCTAssertEqual(phone.position, 30)

        phone.date += 300
        try await phone.pull((news, 50, phone.date - 10))
        XCTAssertEqual(phone.current, news)
        XCTAssertEqual(phone.position, 50)
    }

    @MainActor
    func testThePausedEpisodeMovesToWhereItWentOnElsewhereAndStaysThereAfterARelaunch() async throws {
        let phone = try await Phone(self)
        try await phone.listen(to: phone.app.tech[1], until: 30)
        phone.date += 300
        try await phone.pull((phone.app.tech[1], 70, phone.date - 10))
        XCTAssertEqual(phone.position, 70)

        try await phone.controller.flushPersistence()
        phone.relaunch()
        XCTAssertEqual(phone.current, phone.app.tech[1])
        XCTAssertEqual(phone.position, 70)
    }

    @MainActor
    func testPlayAfterALongPauseHereStartsWhereItJustWentOnElsewhere() async throws {
        let phone = try await Phone(self)
        try await phone.listen(to: phone.app.tech[1], until: 30)
        phone.date += 3_600
        try await phone.pull((phone.app.tech[1], 70, phone.date - 10))
        phone.controller.resumePlayback()

        XCTAssertEqual(phone.position, 70)
        XCTAssertEqual(phone.engine.commands.last, .play(1))
    }

    @MainActor
    func testAnActionIsCarriedOverOnceSoTheListenersOwnChoiceStands() async throws {
        let phone = try await Phone(self)
        let play = (phone.app.news[1], 40, phone.date - 60)
        try await phone.pull(play)
        phone.date += 10
        phone.controller.playEpisode(phone.app.tech[1])
        phone.controller.pausePlayback()

        await phone.controller.carryOverListening()
        try await phone.pull(play)

        XCTAssertEqual(phone.current, phone.app.tech[1])
    }

    @MainActor
    func testNothingIsCarriedOverWhilePlaying() async throws {
        let phone = try await Phone(self)
        phone.controller.playEpisode(phone.app.tech[1])
        phone.engine.emitPrepared(duration: 100)
        phone.date += 300
        try await phone.pull((phone.app.news[1], 40, phone.date - 10))

        XCTAssertEqual(phone.current, phone.app.tech[1])
        XCTAssertEqual(phone.controller.projection.playback.state, .playing)
    }

    @MainActor
    func testFinishedAndOldListeningIsLeftAlone() async throws {
        let phone = try await Phone(self)
        try await phone.pull((phone.app.news[1], 100, phone.date - 10),
                             (phone.app.tech[1], 40, phone.date - 15 * 86_400))
        XCTAssertNil(phone.current)
    }

    /// The update must not swap the paused episode for whatever the server happens to hold.
    @MainActor
    func testTheFirstPullAfterTheUpdateKeepsThePausedEpisode() async throws {
        let phone = try await Phone(self)
        try await phone.listen(to: phone.app.tech[1], until: 30)
        phone.defaults.removeObject(forKey: "playback.carriedOverThrough")
        phone.relaunch()
        phone.date += 300
        try await phone.pull((phone.app.news[1], 40, phone.date - 10))
        XCTAssertEqual(phone.current, phone.app.tech[1])

        phone.date += 300
        try await phone.pull((phone.app.news[1], 60, phone.date - 10))
        XCTAssertEqual(phone.current, phone.app.news[1])
    }

    @MainActor
    func testLeavingAShownEpisodeSavesNoListeningForIt() async throws {
        let phone = try await Phone(self)
        try await phone.pull((phone.app.news[1], 40, phone.date - 60))
        phone.date += 10
        phone.controller.playEpisode(phone.app.tech[1])
        phone.engine.emitPrepared(duration: 100)
        phone.engine.emitTime(25)
        phone.controller.pausePlayback()

        let waiting = try await phone.pendingUploads()
        XCTAssertEqual(waiting, ["t1"])
        XCTAssertEqual(phone.app.store.episode(id: phone.app.news[1])?.progress, 40)
    }

    @MainActor
    func testARelaunchStillDoesNotOpenAShownEpisodeButOpensAPlayedOne() async throws {
        let phone = try await Phone(self)
        try await phone.pull((phone.app.news[1], 40, phone.date - 60))
        try await phone.controller.flushPersistence()
        phone.relaunch()
        XCTAssertEqual(phone.current, phone.app.news[1])
        XCTAssertEqual(phone.position, 40)
        XCTAssertTrue(phone.engine.items.isEmpty)

        phone.controller.resumePlayback()
        phone.controller.pausePlayback()
        try await phone.controller.flushPersistence()
        phone.relaunch()
        XCTAssertEqual(phone.engine.items.count, 1)
    }

    /// Play on it would start it over, and un-finish it on every device.
    @MainActor
    func testAShownEpisodeFinishedElsewhereMakesWay() async throws {
        let phone = try await Phone(self)
        phone.controller.addToQueue(phone.app.extra[1])
        try await phone.pull((phone.app.news[1], 40, phone.date - 60))
        phone.date += 300
        try await phone.pull((phone.app.news[1], 100, phone.date - 10))

        XCTAssertEqual(phone.current, phone.app.extra[1])
        XCTAssertEqual(phone.controller.projection.playback.state, .paused)
        XCTAssertTrue(phone.engine.items.isEmpty)
        let waiting = try await phone.pendingUploads()
        XCTAssertEqual(waiting, [])
    }

    /// Another device's clock runs ahead: what the listener picks here must not reopen its older actions.
    @MainActor
    func testAnActionFromAClockAheadIsNotCarriedOverAgain() async throws {
        let phone = try await Phone(self)
        let ahead = (phone.app.news[1], 40, phone.date + 120)
        try await phone.pull(ahead)
        XCTAssertEqual(phone.current, phone.app.news[1])
        phone.controller.playEpisode(phone.app.tech[1])
        phone.controller.pausePlayback()

        try await phone.pull(ahead)
        XCTAssertEqual(phone.current, phone.app.tech[1])
    }

    /// The headphones going away ends in a pause; a phone call holds the player until it is over.
    @MainActor
    func testCarryOverWaitsForAnInterruptionToEndButNotForALostRoute() async throws {
        let phone = try await Phone(self)
        phone.controller.playEpisode(phone.app.tech[1])
        phone.engine.emitPrepared(duration: 100)
        phone.engine.emit(.interruptionBegan)
        phone.date += 300
        try await phone.pull((phone.app.news[1], 40, phone.date - 10))
        XCTAssertEqual(phone.current, phone.app.tech[1])

        phone.engine.emit(.interruptionEnded(shouldResume: false))
        await phone.controller.carryOverListening()
        XCTAssertEqual(phone.current, phone.app.news[1])
    }

    @MainActor
    func testAnInterruptionThatNeverEndsStopsHoldingThePlayer() async throws {
        let phone = try await Phone(self)
        phone.controller.playEpisode(phone.app.tech[1])
        phone.engine.emitPrepared(duration: 100)
        phone.engine.emit(.interruptionBegan)
        phone.date += 11 * 60
        try await phone.pull((phone.app.news[1], 40, phone.date - 10))
        XCTAssertEqual(phone.current, phone.app.news[1])

        phone.engine.emit(.interruptionEnded(shouldResume: true))
        XCTAssertEqual(phone.controller.projection.playback.state, .paused, "Nothing starts by itself any more")
    }

    @MainActor
    func testALongInterruptionResumesUnlessTheEpisodeWentOnElsewhere() async throws {
        for wentOn in [false, true] {
            let phone = try await Phone(self)
            phone.controller.playEpisode(phone.app.tech[1])
            phone.engine.emitPrepared(duration: 100)
            phone.engine.emit(.interruptionBegan)
            phone.date += 11 * 60
            if wentOn {
                try await phone.pull((phone.app.tech[1], 70, phone.date - 10))
                XCTAssertEqual(phone.position, 70)
            } else {
                await phone.controller.carryOverListening()
            }
            phone.engine.emit(.interruptionEnded(shouldResume: true))
            XCTAssertEqual(phone.controller.projection.playback.state, wentOn ? .paused : .playing)
        }
    }

    @MainActor
    func testAnEpisodePlayedHereGoesFirstInUpNextButAShownOneDoesNot() async throws {
        let phone = try await Phone(self)
        try await phone.listen(to: phone.app.tech[1], until: 30)
        phone.controller.addToQueue(phone.app.tech[2])
        phone.date += 300
        try await phone.pull((phone.app.news[1], 40, phone.date - 10))
        XCTAssertEqual(phone.controller.upcoming, [phone.app.tech[1], phone.app.tech[2]])

        phone.date += 300
        try await phone.pull((phone.app.extra[1], 20, phone.date - 10))
        XCTAssertEqual(phone.current, phone.app.extra[1])
        XCTAssertEqual(phone.controller.upcoming, [phone.app.tech[1], phone.app.tech[2]])
    }

    /// The Watch's newer session must win over one dated by an older listen elsewhere.
    @MainActor
    func testACarryOverIsDatedByTheListeningElsewhere() async throws {
        let phone = try await Phone(self)
        let listened = phone.date - 60
        try await phone.pull((phone.app.news[1], 40, listened))
        XCTAssertEqual(phone.controller.takeCarryOverDate(), listened)
        XCTAssertNil(phone.controller.takeCarryOverDate(), "A later change here is dated when it is made")
    }

    @MainActor
    func testOnlyAPauseOfPlayingAudioIsReportedNotSeeksWhilePaused() async throws {
        let phone = try await Phone(self)
        var pauses = 0
        phone.controller.onListeningPaused = { pauses += 1 }
        phone.controller.playEpisode(phone.app.tech[1])
        phone.engine.emitPrepared(duration: 100)
        phone.controller.pausePlayback()
        XCTAssertEqual(pauses, 1)

        phone.controller.seek(to: 50)
        phone.controller.seek(to: 80)
        XCTAssertEqual(pauses, 1)
    }
}
