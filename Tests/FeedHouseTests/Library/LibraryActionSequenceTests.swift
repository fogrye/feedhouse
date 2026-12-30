import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Random sequences of listener and sync actions against the real on-disk library and player. After every step the
/// library the store patched must equal one rebuilt from disk, and the queue, Home, progress, interruption and
/// relaunch rules must hold. Bugs that need several actions in a row escape single-action tests.
///
/// The default run is a fixed set of seeds. More seeds: `TEST_RUNNER_FEEDHOUSE_SEQUENCE_SEEDS=500 xcodebuild test …`
/// (xcodebuild strips the `TEST_RUNNER_` prefix); one seed: `…_SEQUENCE_SEED=17`; longer runs: `…_SEQUENCE_STEPS=120`.
final class LibraryActionSequenceTests: XCTestCase {
    @MainActor
    func testRandomActionSequencesKeepTheLibraryConsistent() async throws {
        let environment = ProcessInfo.processInfo.environment
        let steps = environment["FEEDHOUSE_SEQUENCE_STEPS"].flatMap(Int.init) ?? 60
        let seeds: [UInt64] = environment["FEEDHOUSE_SEQUENCE_SEED"].flatMap(UInt64.init).map { [$0] }
            ?? Array(1...(environment["FEEDHOUSE_SEQUENCE_SEEDS"].flatMap(UInt64.init) ?? 20))
        let started = Date()
        let effects = Effects()
        for seed in seeds {
            let run = try await SequenceRun.generate(
                seed: seed, steps: steps, directory: try makeTemporaryDirectory(), effects: effects
            )
            guard let failure = run.failure else { continue }
            let shortest = try await SequenceRun.shrink(seed: seed, actions: Array(run.actions.prefix(failure.step + 1)),
                                                        tag: failure.tag) { try self.makeTemporaryDirectory() }
            XCTFail(failure.report(seed: seed, actions: run.actions, shortest: shortest))
        }
        print("LibraryActionSequenceTests: \(seeds.count) seeds × \(steps) steps in "
              + String(format: "%.1f s", Date().timeIntervalSince(started)) + "; \(effects)")
    }

    // MARK: Bugs the sequences found

    /// Up Next saved while nothing played comes back in the player after relaunch: `PlaybackController.init` used to
    /// publish only when it restored a current episode.
    @MainActor
    func testUpNextWithoutACurrentEpisodeShowsAfterRelaunch() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let store = try await LibraryStore.open(storeURL: storeURL)
        let episodes = try await store.followTestPodcast()
        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        PlayerProxy(controller: controller, artworkStore: ArtworkStore()).addToQueue(episodes.a)
        try await controller.flushPersistence()
        XCTAssertEqual(store.session.queue, [episodes.a])

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let player = PlayerProxy(
            controller: PlaybackController(library: reopened, engine: ManualPlaybackEngine()), artworkStore: ArtworkStore()
        )
        XCTAssertEqual(player.queue.map(\.episodeID), [episodes.a])
    }

    /// Finished, then scrubbed back: playing another episode puts an episode started from Up Next first in Up Next.
    /// Its own switch checkpoint reports it still played, which used to drop it from Up Next.
    @MainActor
    func testFinishedEpisodeScrubbedBackStaysInUpNextWhenInterrupted() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast()
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        player.addToQueue(episodes.a)
        player.playQueued(episodes.a)
        engine.emitPrepared(duration: 100)
        player.setSleepEndOfEpisode()
        engine.emitEnded(position: 100)
        player.seek(to: 50)
        try await controller.flushPersistence()
        XCTAssertTrue(try XCTUnwrap(store.episode(id: episodes.a)).isPlayed)

        player.playEpisode(episodes.b)
        try await controller.flushPersistence()
        XCTAssertEqual(player.playback.identity?.episodeID, episodes.b)
        XCTAssertEqual(player.queue.map(\.episodeID), [episodes.a])
    }

    /// An interrupted episode comes back from Up Next where the player left it, even when a remote checkpoint has
    /// since raised its stored progress, and relaunch restores it there: selecting it used to store the progress as
    /// the session position, which a background save before the next time event left on disk.
    @MainActor
    func testInterruptedEpisodeResumedFromUpNextRelaunchesWhereItPlayed() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let store = try await LibraryStore.open(storeURL: storeURL)
        let episodes = try await store.followTestPodcast()
        let generation = UUID()
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!, username: "user", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: GPodderServerKind.standard.rawValue, actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: ["https://example.com/feed.xml"], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1), activeEpisodeID: nil, at: Date()
        )
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        player.addToQueue(episodes.a)
        player.playQueued(episodes.a)
        engine.emitPrepared(duration: 100)
        engine.emitTime(20)
        try await controller.flushPersistence()
        // Another device listened further while this one plays A.
        let laptop = Int(Date().timeIntervalSince1970) + 100
        try await store.commitRemoteEpisodeActions(
            [GPodderEpisodeAction(podcast: "https://example.com/feed.xml", episode: "https://example.com/a.mp3",
                                  guid: "a", action: "play", timestamp: laptop, position: 60, started: 0, total: 100)],
            cursor: 2, responseServerTime: Date(timeIntervalSince1970: TimeInterval(laptop)), pulledAt: Date(),
            isFullPull: false, activeEpisodeID: controller.activeEpisodeID, expectedGeneration: generation
        )
        XCTAssertEqual(store.episode(id: episodes.a)?.progress, 60)

        player.addToQueue(episodes.b)
        player.playQueued(episodes.b)
        player.playQueued(episodes.a)
        XCTAssertEqual(controller.projection.clock.position, 20)
        try await controller.saveAndFlushForBackground()

        let restored = PlaybackController(library: try await LibraryStore.open(storeURL: storeURL), engine: ManualPlaybackEngine())
        XCTAssertEqual(restored.projection.playback.identity?.episodeID, episodes.a)
        XCTAssertEqual(restored.projection.clock.position, 20)
    }
}

// MARK: - Actions

/// An episode by show slot and GUID: feed IDs are random per run, so recorded actions name episodes this way.
private struct Ref: Hashable, CustomStringConvertible {
    let show: Int
    let guid: String
    var description: String { guid }
}

private enum FeedChange: CustomStringConvertible {
    case newEpisode(guid: String, duration: Int)
    case drop(String)
    case redate(String, days: Int)
    case duration(String, Int?)
    case declaredGUID(String?)

    var description: String {
        switch self {
        case let .newEpisode(guid, duration): "adds \(guid) (\(duration)s)"
        case .drop(let guid): "stops listing \(guid)"
        case let .redate(guid, days): "moves \(guid) by \(days) days"
        case let .duration(guid, seconds): "gives \(guid) duration \(seconds.map(String.init) ?? "none")"
        case .declaredGUID(let guid): "declares GUID \(guid ?? "none")"
        }
    }
}

private enum Action: CustomStringConvertible {
    /// An episode row's play button.
    case play(Ref)
    /// Pauses before the episode loads: a replay waits for its new pass to be saved.
    case playThenPause(Ref)
    /// A transcript paragraph.
    case playAt(Ref, Int)
    /// An Up Next row.
    case playQueued(Ref)
    case togglePlayPause
    /// Time passes; while playing, the engine reports the position it reached.
    case tick(Int)
    /// The engine reaches the end of the item.
    case finish
    case seek(percent: Int)
    case skip(forward: Bool)
    /// Headphones' next with Headphone Controls on Next Episode.
    case nextEpisode
    case rate(Double)
    case sleepAtEndOfEpisode
    case setPlayed(Ref, Bool)
    case enqueue(Ref)
    case playNext(Ref)
    case dequeue(Ref)
    case move(from: Int, to: Int)
    case clearQueue
    case catchUp(show: Int)
    /// "Catch Up from Here" on an episode.
    case catchUpFrom(Ref)
    case follow(show: Int)
    case unfollow(show: Int)
    case refresh(show: Int, FeedChange)
    /// Another device's gPodder play action, pulled the way sync pulls it. 0 starts a new pass.
    case remote(Ref, position: Int)
    /// A paired Watch's listening update for the episode.
    case companion(Ref, position: Int)
    /// A paired Watch's newer playback session, which `PhoneCompanion` takes only while the player is stopped.
    case watchSession(Ref, upNext: [Ref])
    /// A subscription change pulled from the sync server.
    case serverSubscription(show: Int, subscribed: Bool)
    /// What the download service records once a download finishes, and when one is removed.
    case download(Ref)
    case removeDownload(Ref)
    case relaunch(background: Bool)
    /// New Group from followed shows (any of which may since have been unfollowed).
    case createGroup(shows: [Int])
    /// A chip or Groups sheet row: the group joins the plan and its lineup is queued, or leaves the plan.
    case togglePlan(group: Int)
    /// A Group's Play Now.
    case playGroup(group: Int)
    case setAfterPlan(stop: Bool)
    case clearPlan
    /// Group Settings: episode order, rotation, played episodes and filters.
    case groupSettings(group: Int, rules: GroupPlaybackRules)
    /// Everything Else Settings, from the Then row's menu.
    case everythingElseRules(GroupPlaybackRules)

    var description: String {
        switch self {
        case .play(let ref): "play \(ref)"
        case .playThenPause(let ref): "play \(ref) and pause while it loads"
        case let .playAt(ref, seconds): "play \(ref) at \(seconds)s"
        case .playQueued(let ref): "play queued \(ref)"
        case .togglePlayPause: "play/pause"
        case .tick(let seconds): "tick \(seconds)s"
        case .finish: "reach the end"
        case .seek(let percent): "seek to \(percent)%"
        case .skip(let forward): forward ? "skip forward" : "skip back"
        case .nextEpisode: "next episode"
        case .rate(let rate): "rate \(rate)"
        case .sleepAtEndOfEpisode: "sleep at end of episode"
        case let .setPlayed(ref, played): played ? "mark played \(ref)" : "mark unplayed \(ref)"
        case .enqueue(let ref): "add \(ref) to Up Next"
        case .playNext(let ref): "play \(ref) next"
        case .dequeue(let ref): "remove \(ref) from Up Next"
        case let .move(from, to): "move Up Next row \(from) to \(to)"
        case .clearQueue: "clear Up Next"
        case .catchUp(let show): "queue show \(show) to catch up"
        case .catchUpFrom(let ref): "catch up from \(ref)"
        case .follow(let show): "follow show \(show)"
        case .unfollow(let show): "unfollow show \(show)"
        case let .refresh(show, change): "refresh show \(show), which \(change)"
        case let .remote(ref, position): "remote play \(ref) at \(position)s"
        case let .companion(ref, position): "Watch update \(ref) at \(position)s"
        case let .watchSession(ref, upNext): "Watch session \(ref), Up Next \(upNext)"
        case let .serverSubscription(show, subscribed): "server \(subscribed ? "adds" : "removes") show \(show)"
        case .download(let ref): "download \(ref)"
        case .removeDownload(let ref): "remove the download of \(ref)"
        case .relaunch(let background): background ? "relaunch after background" : "relaunch after a kill"
        case .createGroup(let shows): "create a group of shows \(shows)"
        case .togglePlan(let group): "toggle group \(group) in the plan"
        case .playGroup(let group): "play group \(group) now"
        case .setAfterPlan(let stop): stop ? "stop after the plan" : "play everything else after the plan"
        case .clearPlan: "clear the plan"
        case let .groupSettings(group, rules): "set group \(group) to \(Self.describe(rules))"
        case .everythingElseRules(let rules): "set Everything else to \(Self.describe(rules))"
        }
    }

    private static func describe(_ rules: GroupPlaybackRules) -> String {
        "\(rules.episodeOrder), \(rules.rotation), played \(rules.playedEpisodes), "
            + "max \(rules.filters.maximumLength.map { "\(Int($0))s" } ?? "none"), \(rules.filters.publishedWithin)"
            + (rules.filters.skipsTrailersAndBonus ? ", no trailers" : "")
            + (rules.filters.perPodcastLimit.map { ", latest \($0) per podcast" } ?? "")
    }
}

private struct Failure {
    let step: Int
    let message: String
    /// The invariant, e.g. `[rebuild]`.
    var tag: Substring { message.prefix { $0 != " " } }

    func report(seed: UInt64, actions: [Action], shortest: [Action]?) -> String {
        func list(_ actions: [Action]) -> String {
            actions.enumerated().map { "  \($0.offset): \($0.element)" }.joined(separator: "\n")
        }
        return "Seed \(seed) broke \(tag) at step \(step) (\(actions[step])): \(message)\n"
            + "Actions:\n\(list(Array(actions.prefix(step + 1))))"
            + (shortest.map { "\nShortest sequence that still breaks \(tag):\n\(list($0))" } ?? "")
    }
}

/// How many actions of each kind ran and how many changed the library, so a quiet run shows it exercised them.
private final class Effects: CustomStringConvertible {
    private var counts: [String: (ran: Int, changed: Int)] = [:]

    func record(_ action: Action, changed: Bool) {
        let kind = Mirror(reflecting: action).children.first?.label ?? "\(action)"
        counts[kind, default: (0, 0)].ran += 1
        if changed { counts[kind, default: (0, 0)].changed += 1 }
    }

    var description: String {
        "changed/ran " + counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.changed)/\($0.value.ran)" }
            .joined(separator: ", ")
    }
}

// MARK: - Running

@MainActor
private struct SequenceRun {
    var actions: [Action] = []
    var failure: Failure?

    /// Generates and runs `steps` actions for `seed`, stopping at the first broken invariant.
    static func generate(seed: UInt64, steps: Int, directory: URL, effects: Effects) async throws -> SequenceRun {
        let app = try await SequenceApp.launch(seed: seed, directory: directory, effects: effects)
        var rng = SplitMix64(seed: seed ^ 0x5EED_AC71_0A5E_0F75)
        var run = SequenceRun()
        for step in 0..<steps {
            let action = app.nextAction(using: &rng)
            run.actions.append(action)
            if let message = try await app.perform(action) {
                run.failure = Failure(step: step, message: message)
                break
            }
        }
        return run
    }

    /// Replays recorded `actions` on the library `seed` sets up; the first broken invariant, if any.
    static func replay(seed: UInt64, actions: [Action], directory: URL) async throws -> Failure? {
        let app = try await SequenceApp.launch(seed: seed, directory: directory, effects: Effects())
        for (step, action) in actions.enumerated() {
            if let message = try await app.perform(action) { return Failure(step: step, message: message) }
        }
        return nil
    }

    /// Drops actions one at a time while the rest still break the same invariant, for up to a minute. The first
    /// failing step already ends the shortest failing prefix; this removes the actions it didn't need. Nil when
    /// the result doesn't reproduce twice, since wall-clock stamps and feed ID order vary between runs.
    static func shrink(
        seed: UInt64, actions: [Action], tag: Substring, directory: () throws -> URL
    ) async throws -> [Action]? {
        let deadline = Date().addingTimeInterval(60)
        var shortest = actions
        var index = shortest.count - 2
        while index >= 0, Date() < deadline {
            var candidate = shortest
            candidate.remove(at: index)
            if let failure = try await replay(seed: seed, actions: candidate, directory: try directory()),
               failure.tag == tag {
                shortest = Array(candidate.prefix(failure.step + 1))
            }
            index = min(index - 1, shortest.count - 2)
        }
        for _ in 0..<2 {
            guard try await replay(seed: seed, actions: shortest, directory: try directory())?.tag == tag else {
                return nil
            }
        }
        return shortest
    }
}

// MARK: - The app under test

@MainActor
private final class SequenceApp {
    private struct Show {
        let url: URL
        var declaredGUID: String?
        var episodes: [Episode]
    }

    /// The player as it was before a switch to another episode.
    private struct Interruption {
        let previous: EpisodeID
        let target: EpisodeID
        let position: TimeInterval
        let duration: TimeInterval?
        let didReachEnd: Bool
        /// The unfinished episode was started from Up Next, so leaving it puts it back.
        let fromUpNext: Bool
        /// It was Up Next's own automatic entry rather than the listener's.
        let isAutomatic: Bool
        /// It was a catch-up's row.
        let isCatchUp: Bool
        let passID: UUID?
    }

    private let storeURL: URL
    private let effects: Effects
    private var shows: [Show]
    private var feedIDs: [FeedID] = []
    private let clock = ManualClock()
    private let defaultsName = "FeedHouseSequence.\(UUID().uuidString)"
    private var groups: GroupLibrary!
    private var planner: UpNextPlanner!
    private var groupIDs: [UUID] = []
    /// The playing episode, when it was started from Up Next (a row, an advance, a group's Play Now) rather than
    /// picked from elsewhere: what leaving it has to put back.
    private var startedFromUpNext: EpisodeID?
    private var store: LibraryStore!
    private var engine: ManualPlaybackEngine!
    private var controller: PlaybackController!
    private var player: PlayerProxy!
    private var episodeActions: EpisodeActions!
    private let home = HomeViewModel()
    /// The engine item this harness last reported a duration for, the way AVPlayer reports one once it loads.
    private var preparedIdentity: PlaybackIdentity?
    private var syncGeneration = UUID()
    private var syncCursor = 1
    /// The last remote or Watch timestamp, in whole seconds; each one is later than every local stamp so far.
    private var externalTime = 0
    private var addedEpisodes = 0
    /// Episodes an interruption put back at the front of Up Next, with the position they left at. Playing one
    /// again resumes there. Forgotten once the app forgets it: relaunch, a listening change, or leaving Up Next. The
    /// listening pass it was left in goes with it: a remote restart held back while it played, and applied when it
    /// was interrupted, starts it over.
    private var interruptedAt: [EpisodeID: (position: TimeInterval, passID: UUID?)] = [:]

    private init(storeURL: URL, shows: [Show], effects: Effects) {
        self.storeURL = storeURL
        self.shows = shows
        self.effects = effects
    }

    deinit {
        UserDefaults(suiteName: defaultsName)?.removePersistentDomain(forName: defaultsName)
    }

    /// Three followed shows of 5–15 episodes, newest first, a few without a date or duration, and a sync account.
    static func launch(seed: UInt64, directory: URL, effects: Effects) async throws -> SequenceApp {
        var rng = SplitMix64(seed: seed)
        let newest = Date(timeIntervalSince1970: 1_780_000_000)
        let shows = (0..<3).map { show in
            Show(url: URL(string: "https://example.com/show\(show).xml")!, declaredGUID: nil,
                 episodes: (0..<Int.random(in: 5...15, using: &rng)).map { index in
                     episode(
                        "s\(show)e\(index)",
                        date: Int.random(in: 0..<10, using: &rng) == 0 ? nil
                            : newest.addingTimeInterval(-Double(index) * 86_400 - Double(show) * 3_600),
                        duration: Int.random(in: 0..<8, using: &rng) == 0 ? nil : Int.random(in: 120...3_600, using: &rng)
                     )
                 })
        }
        let app = SequenceApp(
            storeURL: directory.appendingPathComponent("library.store"), shows: shows, effects: effects
        )
        app.store = try await LibraryStore.open(storeURL: app.storeURL)
        for show in shows.indices {
            app.feedIDs.append(try await app.store.follow(app.podcast(show)).feedID)
        }
        _ = try await app.store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!, username: "user", deviceID: "phone"
            ),
            generation: app.syncGeneration, credentialKey: "account.\(app.syncGeneration.uuidString).secret",
            serverKindRaw: GPodderServerKind.standard.rawValue, actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: shows.map(\.url.absoluteString), remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: app.clock.now
        )
        app.startPlayer()
        try await app.settle()
        return app
    }

    private static func episode(_ guid: String, date: Date?, duration: Int?) -> Episode {
        Episode(guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                publicationDate: date, duration: duration.map(TimeInterval.init))
    }

    private func podcast(_ show: Int) -> Podcast {
        Podcast(requestedURL: shows[show].url, effectiveURL: shows[show].url, title: "Show \(show)",
                declaredGUID: shows[show].declaredGUID, episodes: shows[show].episodes)
    }

    private func startPlayer() {
        engine = ManualPlaybackEngine(automaticallyPrepare: true)
        controller = PlaybackController(library: store, engine: engine, now: { [clock] in clock.now })
        player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        groups = GroupLibrary(defaults: UserDefaults(suiteName: defaultsName)!)
        planner = UpNextPlanner(groups: groups, library: store, now: { [clock] in clock.now })
        planner.attach(player: player, controller: controller)
        episodeActions = EpisodeActions(library: store, player: player)
        preparedIdentity = nil
    }

    private func id(_ ref: Ref) -> EpisodeID {
        EpisodeID(feedID: feedIDs[ref.show], guid: ref.guid)
    }

    private func ref(_ id: EpisodeID) -> Ref {
        Ref(show: feedIDs.firstIndex(of: id.feedID) ?? -1, guid: id.guid)
    }

    private func name(_ id: EpisodeID?) -> String {
        id.map { ref($0).description } ?? "none"
    }

    private var current: EpisodeID? { player.playback.identity?.episodeID }
    /// The player's position. The proxy's clock stops following it while the app is in the background, as the test
    /// host can be, so this reads the controller's.
    private var position: TimeInterval { controller.projection.clock.position }
    private var queue: [EpisodeID] { player.queue.map(\.episodeID) }
    private var followed: Set<FeedID> { Set(store.podcasts.map(\.feedID)) }

    // MARK: Generating

    func nextAction(using rng: inout SplitMix64) -> Action {
        let all = store.allEpisodes
        // Half the picks are episodes something is already happening to.
        let busy = all.filter { $0.id == current || queue.contains($0.id) || $0.isListened && !$0.isPlayed }.map(\.id)
        let episode = ref(Bool.random(using: &rng) && !busy.isEmpty ? busy.randomElement(using: &rng)!
                          : all.randomElement(using: &rng)!.id)
        let queued = queue.randomElement(using: &rng).map(ref) ?? episode
        let show = Int.random(in: 0..<shows.count, using: &rng)
        let duration = store.episode(id: id(episode))?.duration.map(Int.init) ?? 600
        switch Int.random(in: 0..<129, using: &rng) {
        case 0..<12: return .play(episode)
        case 12..<14: return .playAt(episode, Int.random(in: 0...duration, using: &rng))
        case 14..<19: return .playQueued(queued)
        case 19..<26: return .togglePlayPause
        case 26..<38: return .tick(Int.random(in: 0..<10, using: &rng) == 0
                                   ? Int.random(in: 1_800...3_600, using: &rng) : Int.random(in: 1...120, using: &rng))
        case 38..<43: return .finish
        case 43..<47: return .seek(percent: Int.random(in: 0...100, using: &rng))
        case 47..<49: return .skip(forward: Bool.random(using: &rng))
        case 49..<50: return .nextEpisode
        case 50..<52: return .rate([0.75, 1, 1.25, 1.5, 2].randomElement(using: &rng)!)
        case 52..<54: return .sleepAtEndOfEpisode
        case 54..<62: return .setPlayed(episode, Bool.random(using: &rng))
        case 62..<68: return .enqueue(episode)
        case 68..<71: return .playNext(episode)
        case 71..<74: return .dequeue(queued)
        case 74..<77: return .move(from: Int.random(in: 0..<max(1, queue.count), using: &rng),
                                   to: Int.random(in: 0...queue.count, using: &rng))
        case 77..<78: return .clearQueue
        case 78..<80: return .catchUp(show: show)
        case 80..<82: return followed.contains(feedIDs[show]) ? .unfollow(show: show) : .follow(show: show)
        case 82..<87: return .refresh(show: show, feedChange(show, using: &rng))
        case 87..<92:
            let position = [0, duration, Int.random(in: 1...duration, using: &rng)].randomElement(using: &rng)!
            return .remote(episode, position: position)
        case 92..<95: return .companion(episode, position: Int.random(in: 0...duration, using: &rng))
        case 95..<96: return .playQueued(queued)
        case 96..<99: return .download(episode)
        case 99..<100: return .removeDownload(store.downloads.keys.randomElement(using: &rng).map(ref) ?? episode)
        case 100..<102: return .serverSubscription(show: show, subscribed: Bool.random(using: &rng))
        case 102..<104: return all.filter(\.isPlayed).randomElement(using: &rng).map { Action.playThenPause(ref($0.id)) } ?? .play(episode)
        case 104..<106:
            let upNext = (0..<Int.random(in: 0...3, using: &rng)).map { _ in ref(all.randomElement(using: &rng)!.id) }
            return .watchSession(episode, upNext: upNext)
        case 106..<110: return .relaunch(background: Bool.random(using: &rng))
        case 110..<113:
            let picks = (0..<shows.count).filter { _ in Bool.random(using: &rng) }
            return .createGroup(shows: picks.isEmpty ? [show] : picks)
        case 113..<118: return .togglePlan(group: Int.random(in: 0..<4, using: &rng))
        case 118..<121: return .playGroup(group: Int.random(in: 0..<4, using: &rng))
        case 121..<122: return .setAfterPlan(stop: Bool.random(using: &rng))
        case 122..<124:
            return .groupSettings(group: Int.random(in: 0..<4, using: &rng), rules: randomRules(using: &rng))
        case 124..<126: return .everythingElseRules(randomRules(using: &rng))
        case 126..<128: return .catchUpFrom(episode)
        default: return .clearPlan
        }
    }

    private func randomRules(using rng: inout SplitMix64) -> GroupPlaybackRules {
        GroupPlaybackRules(
            episodeOrder: Bool.random(using: &rng) ? .newestFirst : .oldestFirst,
            rotation: [.onePerPodcast, .podcastByPodcast, .byReleaseDate].randomElement(using: &rng)!,
            playedEpisodes: Bool.random(using: &rng) ? .skip : .include,
            filters: GroupEpisodeFilters(
                maximumLength: [nil, nil, 300, 900, 1_800].randomElement(using: &rng)!,
                publishedWithin: GroupPublishedWithin.allCases.randomElement(using: &rng)!,
                skipsTrailersAndBonus: Bool.random(using: &rng),
                perPodcastLimit: [nil, 1, 2, 3, 5, 10].randomElement(using: &rng)!
            )
        )
    }

    private func feedChange(_ show: Int, using rng: inout SplitMix64) -> FeedChange {
        let guid = shows[show].episodes.randomElement(using: &rng)?.guid ?? "s\(show)e0"
        switch Int.random(in: 0..<5, using: &rng) {
        case 0:
            addedEpisodes += 1
            return .newEpisode(guid: "s\(show)n\(addedEpisodes)", duration: Int.random(in: 120...3_600, using: &rng))
        case 1: return .drop(guid)
        case 2: return .redate(guid, days: Int.random(in: -3...3, using: &rng))
        case 3: return .duration(guid, Bool.random(using: &rng) ? Int.random(in: 120...3_600, using: &rng) : nil)
        default: return .declaredGUID(Bool.random(using: &rng) ? UUID(uuidString: "917393e3-1b1e-5cef-ace4-edaa54e1f81\(show)")!
                                        .uuidString.lowercased() : nil)
        }
    }

    // MARK: Performing

    /// Performs `action` the way the app's screens and services do, lets every write land, then checks the
    /// invariants. Returns the first broken one.
    func perform(_ action: Action) async throws -> String? {
        let revision = store.snapshotRevision
        let previousIdentity = player.playback.identity
        var interruption: Interruption?
        var explicitStart = false
        // Whether an episode this action makes current came from Up Next: its rows and advances, not a pick elsewhere.
        var startsFromUpNext = true
        switch action {
        case .play(let ref):
            guard let episode = store.episode(id: id(ref)) else { break }
            startsFromUpNext = queue.contains(id(ref))
            interruption = interrupting(id(ref))
            PodcastEpisodeRowsViewModel().primaryAction(for: episode, player: player)
        case .playThenPause(let ref):
            guard let episode = store.episode(id: id(ref)) else { break }
            startsFromUpNext = queue.contains(id(ref))
            interruption = interrupting(id(ref))
            PodcastEpisodeRowsViewModel().primaryAction(for: episode, player: player)
            if player.playback.state == .loading { player.togglePlayPause() }
        case let .playAt(ref, seconds):
            startsFromUpNext = queue.contains(id(ref))
            interruption = interrupting(id(ref))
            explicitStart = true
            player.playEpisode(id(ref), startingAt: TimeInterval(seconds))
        case .playQueued(let ref):
            interruption = interrupting(id(ref))
            player.playQueued(id(ref))
        case .togglePlayPause:
            player.togglePlayPause()
        case .tick(let seconds):
            clock.now.addTimeInterval(TimeInterval(seconds))
            if player.playback.state == .playing, let identity = player.playback.identity {
                let end = player.playback.duration ?? .infinity
                // Stops short of the end: reaching it is its own action.
                let reached = min(position + TimeInterval(seconds) * player.playback.rate, max(position, end - 1))
                engine.emitTime(reached, identity: identity)
            }
        case .finish:
            if player.playback.state == .playing, let identity = player.playback.identity {
                engine.emitEnded(position: player.playback.duration, identity: identity)
            }
        case .seek(let percent):
            player.seek(to: (player.playback.duration ?? 600) * TimeInterval(percent) / 100)
        case .skip(let forward):
            if forward { player.skipForward() } else { player.skipBackward() }
        case .nextEpisode:
            controller.playNextEpisode()
        case .rate(let rate):
            player.setRate(rate)
        case .sleepAtEndOfEpisode:
            player.setSleepEndOfEpisode()
        case let .setPlayed(ref, played):
            interruptedAt[id(ref)] = nil
            try? await episodeActions.setPlayed(id(ref), isPlayed: played)
        case .enqueue(let ref):
            player.addToQueue(id(ref))
        case .playNext(let ref):
            player.playNext(id(ref))
        case .dequeue(let ref):
            player.removeQueue(id(ref))
        case let .move(from, to):
            // The list's drag: only Everything else rows move, by offsets within that section.
            let viewModel = QueueViewModel()
            let layout = viewModel.planLayout(queue: player.queue, groups: groups, planner: planner)
            // Everything else's rows follow the listener's and don't move.
            let rest = layout.own
            viewModel.moveRest(from: IndexSet(integer: from), to: to, rest: rest, player: player)
        case .clearQueue:
            player.clearQueue()
        case .catchUp(let show):
            guard let start = planner.catchUpStart(for: feedIDs[show]) else { break }
            if let message = catchUpStartViolation(start, feedID: feedIDs[show]) { return message }
            planner.startCatchUp(feedID: feedIDs[show], from: start)
        case .catchUpFrom(let ref):
            guard let episode = store.episode(id: id(ref)) else { break }
            planner.startCatchUp(feedID: id(ref).feedID, from: episode.publicationDate ?? .distantPast)
        case .follow(let show):
            _ = try await store.follow(podcast(show))
        case .unfollow(let show):
            try await store.unfollow(feedID: feedIDs[show])
        case let .refresh(show, change):
            apply(change, to: show)
            try await store.commitFeedRefresh(
                feedID: feedIDs[show], outcome: .modified(podcast(show), FeedResponseMetadata()),
                at: clock.now, alertsAuthorized: false
            )
            planner.feedCommitted()
        case let .remote(ref, position):
            try await pullRemotePlay(id(ref), position: position)
        case let .companion(ref, position):
            try await receiveCompanionUpdate(id(ref), position: position)
        case let .watchSession(ref, upNext):
            startsFromUpNext = false
            controller.adoptSession(current: id(ref), upcoming: upNext.map(id), changedAt: clock.now)
        case let .serverSubscription(show, subscribed):
            syncCursor += 1
            _ = try await store.commitRemoteSubscriptions(
                additions: subscribed ? [shows[show].url] : [], removals: subscribed ? [] : [shows[show].url],
                cursor: syncCursor, pulledAt: clock.now, expectedGeneration: syncGeneration
            )
        case .download(let ref):
            try? await store.recordDownload(episodeID: id(ref), relativePath: "downloads/\(ref).mp3", byteCount: 1_000)
        case .removeDownload(let ref):
            try? await store.removeDownload(episodeID: id(ref))
        case .relaunch(let background):
            if let message = try await relaunch(background: background) { return message }
        case .createGroup(let showNumbers):
            guard let group = groups.createGroup(
                name: "Group \(groupIDs.count + 1)", podcastGUIDs: showNumbers.map { podcast($0).guid }
            ) else { break }
            groupIDs.append(group.id)
        case .togglePlan(let number):
            if let id = group(number) { planner.togglePlan(id) }
        case .playGroup(let number):
            guard let id = group(number) else { break }
            if let first = planner.lineup(for: id).first { interruption = interrupting(first) }
            planner.playNow(id)
        case .setAfterPlan(let stop):
            planner.setAfterPlan(stop ? .stop : .playEverythingElse)
        case .clearPlan:
            planner.clearPlan()
        case let .groupSettings(number, rules):
            guard let id = group(number) else { break }
            groups.update(id) { $0.rules = rules }
        case .everythingElseRules(let rules):
            planner.setEverythingElseRules(rules)
        }
        // Followed-podcast changes reorder Up Next, and sources fill or empty it, after the change has landed.
        for _ in 0 ..< 3 { await Task.yield() }
        if let message = try await settleReportingFailure() { return message }
        planner.reconcile()
        if let message = try await settleReportingFailure() { return message }
        if current != previousIdentity?.episodeID { startedFromUpNext = startsFromUpNext ? current : nil }
        effects.record(action, changed: store.snapshotRevision != revision)
        if let message = resumeViolation(after: previousIdentity, explicitStart: explicitStart) { return message }
        if let interruption, let message = interruptionViolation(interruption) { return message }
        forgetInterruptionsTheAppForgot()
        if let message = playingViolation() ?? planViolation() ?? sourcesViolation() ?? catchUpViolation() {
            return message
        }
        return try await violation()
    }

    /// The group an action's number names: the numbers wrap over the groups created so far.
    private func group(_ number: Int) -> UUID? {
        groupIDs.isEmpty ? nil : groupIDs[number % groupIDs.count]
    }

    private func interrupting(_ target: EpisodeID) -> Interruption? {
        guard let previous = current, previous != target else { return nil }
        let playing = groups.plan.playing
        return Interruption(
            previous: previous, target: target, position: position, duration: player.playback.duration,
            didReachEnd: store.session.didReachEnd, fromUpNext: startedFromUpNext == previous,
            isAutomatic: playing?.episodeID == previous && playing?.owner == .automatic,
            isCatchUp: playing?.episodeID == previous && playing?.owner == .catchUp(previous.feedID),
            passID: store.episode(id: previous)?.listening.passID
        )
    }

    /// Where a catch-up on the feed starts, from every episode of the library.
    private func catchUpStartViolation(_ start: Date, feedID: FeedID) -> String? {
        let expected = RecentEpisodeRules.newestFirst(store.allEpisodes.filter { $0.id.feedID == feedID })
            .prefix { !RecentEpisodeRules.isListened($0.element) }
            .last.map { $0.element.publicationDate ?? .distantPast }
        return expected == start ? nil : "[catchup] starts at \(start), the library's unlistened run starts at "
            + "\(String(describing: expected))"
    }

    /// The oldest unplayed episode published since the catch-up's start that wasn't skipped or isn't playing: its row.
    private func catchUpRow(_ catchUp: PodcastCatchUp) -> EpisodeID? {
        let removed = Set(groups.plan.removedEpisodeIDs)
        let episodes = store.allEpisodes.filter { $0.id.feedID == catchUp.feedID }
        return episodes.enumerated().filter { _, episode in
            !episode.isPlayed && (episode.publicationDate ?? .distantPast) >= catchUp.start
                && !removed.contains(episode.id) && episode.id != current
        }.min { lhs, rhs in
            let (left, right) = (lhs.element.publicationDate ?? .distantPast, rhs.element.publicationDate ?? .distantPast)
            return left == right ? lhs.offset < rhs.offset : left < right
        }?.element.id
    }

    /// The episodes `FeedEpisodeSummary.catchUp` counts, as before catch-up had its own row.
    private func unscheduledCatchUpRun(_ feedID: FeedID) -> [EpisodeID] {
        let recent = RecentEpisodeRules.newestFirst(store.allEpisodes.filter { $0.id.feedID == feedID })
            .prefix { !RecentEpisodeRules.isListened($0.element) }
        let current = self.current ?? store.session.current
        let queued = Set(queue)
        return recent.sorted { lhs, rhs in
            (lhs.element.publicationDate ?? .distantPast, lhs.element.id.guid)
                < (rhs.element.publicationDate ?? .distantPast, rhs.element.id.guid)
        }.compactMap { _, episode in
            episode.id != current && !queued.contains(episode.id) ? episode.id : nil
        }
    }

    private func apply(_ change: FeedChange, to show: Int) {
        func edit(_ guid: String, _ body: (Episode) -> Episode) {
            guard let index = shows[show].episodes.firstIndex(where: { $0.guid == guid }) else { return }
            shows[show].episodes[index] = body(shows[show].episodes[index])
        }
        switch change {
        case let .newEpisode(guid, duration):
            let newest = shows[show].episodes.compactMap(\.publicationDate).max() ?? Date(timeIntervalSince1970: 1_780_000_000)
            shows[show].episodes.insert(
                Self.episode(guid, date: newest.addingTimeInterval(86_400), duration: duration), at: 0
            )
        case .drop(let guid):
            shows[show].episodes.removeAll { $0.guid == guid }
        case let .redate(guid, days):
            edit(guid) { Self.episode(guid, date: $0.publicationDate?.addingTimeInterval(TimeInterval(days) * 86_400),
                                      duration: $0.duration.map(Int.init)) }
        case let .duration(guid, seconds):
            edit(guid) { Self.episode(guid, date: $0.publicationDate, duration: seconds) }
        case .declaredGUID(let guid):
            shows[show].declaredGUID = guid
        }
    }

    /// Stamps each remote or Watch event after everything this device recorded for the episode, the way an event
    /// from another device reaches it later.
    private func externalTimestamp(after local: ListeningState?) -> Int {
        externalTime = max(externalTime + 1, Int(clock.now.timeIntervalSince1970) + 1,
                           Int(local?.updatedAt?.timeIntervalSince1970 ?? 0) + 1,
                           Int(local?.passStartedAt?.timeIntervalSince1970 ?? 0) + 1)
        return externalTime
    }

    /// `GPodderSyncService`'s pull of episode actions: flush the player, then commit with its active episode.
    private func pullRemotePlay(_ episodeID: EpisodeID, position: Int) async throws {
        guard let episode = store.episode(id: episodeID), let show = feedIDs.firstIndex(of: episodeID.feedID) else {
            return
        }
        let total = episode.duration.map(Int.init)
        let timestamp = externalTimestamp(after: episode.listening)
        try await controller.flushPersistence()
        syncCursor += 1
        try await store.commitRemoteEpisodeActions(
            [GPodderEpisodeAction(
                podcast: shows[show].url.absoluteString, episode: episode.enclosureURL.absoluteString,
                guid: episodeID.guid, action: "play", timestamp: timestamp,
                position: total.map { min(position, $0) } ?? position, started: total.map { _ in 0 }, total: total,
                device: "laptop"
            )],
            cursor: syncCursor, responseServerTime: Date(timeIntervalSince1970: TimeInterval(timestamp)),
            pulledAt: clock.now, isFullPull: false, activeEpisodeID: controller.activeEpisodeID,
            expectedGeneration: syncGeneration
        )
        if store.episode(id: episodeID)?.listening != episode.listening { interruptedAt[episodeID] = nil }
    }

    /// `PhoneCompanion`'s merge of a Watch update in the same listening pass; one held back while the episode plays
    /// is dropped here rather than retried.
    private func receiveCompanionUpdate(_ episodeID: EpisodeID, position: Int) async throws {
        guard let episode = store.episode(id: episodeID) else { return }
        let local = episode.listening
        let updatedAt = Date(timeIntervalSince1970: TimeInterval(externalTimestamp(after: local)))
        let played = ProgressRules.isComplete(position: TimeInterval(position), duration: episode.duration)
        let update = CompanionListeningUpdate(episodeID: episodeID, state: ListeningState(
            passID: local.passID, passStartedAt: local.passStartedAt, position: TimeInterval(position),
            furthestPosition: max(local.furthestPosition, TimeInterval(position)), isPlayed: played,
            completedAt: played ? updatedAt : nil, updatedAt: updatedAt
        ))
        _ = try await store.applyCompanionListening(update) { [controller] in controller?.activeEpisodeID }
        if store.episode(id: episodeID)?.listening != local { interruptedAt[episodeID] = nil }
    }

    private func relaunch(background: Bool) async throws -> String? {
        if background {
            do { try await controller.saveAndFlushForBackground() } catch {
                return "[persistence] background save failed: \(error)"
            }
        }
        if let message = try await settleReportingFailure() { return message }
        let current = self.current
        let left = position
        let queue = self.queue
        engine.eventHandler = nil
        store = try await LibraryStore.open(storeURL: storeURL)
        startPlayer()
        interruptedAt = [:]
        if let message = try await settleReportingFailure() { return message }
        // The queue was in plan order when it was saved, and the player puts it in plan order when it starts again.
        guard self.current == current, self.queue == queue else {
            return "[relaunch] restored \(name(self.current)) + \(self.queue.map(name)), left \(name(current)) + \(queue.map(name))"
        }
        guard current != nil else { return nil }
        // Without a background save, only the periodic checkpoint (every 60 s, at up to 2× speed) is on disk.
        let tolerance = background ? 0.001 : 120.001
        let lost = left - position
        guard lost >= -0.001, lost <= tolerance else {
            return "[relaunch] \(name(current)) restored at \(position)s, left at \(left)s"
        }
        return nil
    }

    // MARK: Settling

    /// Lets every queued write land. Store writes call back into the player, whose own writes reach the store
    /// again, so this repeats until a pass changes nothing. Reports the duration of each new engine item once.
    private func settle() async throws {
        while true {
            let revision = store.snapshotRevision
            try await controller.flushPersistence()
            await store.flushPersistence()
            if let identity = engine.currentIdentity, identity == player.playback.identity,
               identity != preparedIdentity {
                preparedIdentity = identity
                // The engine reports a length for every episode, as AVPlayer does once it loads one: 600 s when the
                // feed gave none, which is also the longest position the generator sends remote plays to.
                engine.emitPrepared(duration: store.episode(id: identity.episodeID)?.duration ?? 600, identity: identity)
                continue
            }
            if store.snapshotRevision == revision { return }
        }
    }

    private func settleReportingFailure() async throws -> String? {
        do { try await settle() } catch {
            return "[persistence] a playback write failed: \(error)"
        }
        return nil
    }

    // MARK: Invariants

    private func violation() async throws -> String? {
        if let message = try await rebuildViolation() { return message }
        if let message = queueViolation() { return message }
        if let message = progressViolation() { return message }
        return homeViolation()
    }

    /// The library patched write by write equals one built from every record on disk.
    private func rebuildViolation() async throws -> String? {
        let writes = ReopenWrites()
        let rebuilt = try await LibraryStore.open(storeURL: storeURL, saveHook: writes.record)
        if writes.count > 0 { return "[rebuild] reopening the library wrote to it" }
        if let difference = difference(store.snapshot, rebuilt.snapshot) {
            return "[rebuild] the patched library differs from the rebuilt one in \(difference)"
        }
        if store.libraryList != rebuilt.libraryList {
            return "[rebuild] the library list is \(store.libraryList), rebuilt \(rebuilt.libraryList)"
        }
        for episode in rebuilt.allEpisodes where store.episode(id: episode.id) != episode {
            return "[rebuild] episode(id:) for \(name(episode.id)) is \(String(describing: store.episode(id: episode.id))), "
                + "rebuilt \(episode)"
        }
        return nil
    }

    private func difference(_ live: LibrarySnapshot, _ disk: LibrarySnapshot) -> String? {
        if live.podcasts != disk.podcasts { return "podcasts: \(live.podcasts) vs \(disk.podcasts)" }
        if live.feedSchedules != disk.feedSchedules { return "feed schedules: \(live.feedSchedules) vs \(disk.feedSchedules)" }
        if live.episodes.map(\.id) != disk.episodes.map(\.id) {
            return "episode order: \(live.episodes.map { name($0.id) }) vs \(disk.episodes.map { name($0.id) })"
        }
        for (patched, rebuilt) in zip(live.episodes, disk.episodes) where patched != rebuilt {
            return "episode \(name(patched.id)): \(patched) vs \(rebuilt)"
        }
        if live.downloads != disk.downloads { return "downloads: \(live.downloads) vs \(disk.downloads)" }
        if live.session != disk.session { return "session: \(live.session) vs \(disk.session)" }
        if live.recent.queuedEpisodeIDs != disk.recent.queuedEpisodeIDs {
            return "queued IDs: \(live.recent.queuedEpisodeIDs.map(name)) vs \(disk.recent.queuedEpisodeIDs.map(name))"
        }
        if live.recent.episodeIDs != disk.recent.episodeIDs {
            return "recent pool: \(live.recent.episodeIDs.map(name)) vs \(disk.recent.episodeIDs.map(name))"
        }
        for (feedID, summary) in disk.recent.summaries where live.recent.summaries[feedID] != summary {
            return "show \(feedIDs.firstIndex(of: feedID) ?? -1)'s summary: "
                + "\(String(describing: live.recent.summaries[feedID])) vs \(summary)"
        }
        return live.recent == disk.recent ? nil : "summaries of shows no longer in the library"
    }

    /// Up Next never repeats an episode or holds the current one, and the player and the library agree on both.
    private func queueViolation() -> String? {
        if Set(queue).count != queue.count { return "[queue] Up Next repeats an episode: \(queue.map(name))" }
        if let current, queue.contains(current) { return "[queue] Up Next holds the current \(name(current))" }
        if store.session.current != current || store.session.queue != queue {
            return "[queue] the player shows \(name(current)) + \(queue.map(name)), the library "
                + "\(name(store.session.current)) + \(store.session.queue.map(name))"
        }
        return nil
    }

    /// With a plan, the library's Up Next is exactly the plan's order of itself after every action: the head the
    /// listener placed next, then each plan group's episodes, then the rest. Data that changes under the queue
    /// (an episode played, redated or unfollowed) reorders it as it lands.
    private func planViolation() -> String? {
        let saved = store.session
        let ordered = planner.order(saved.queue, playing: saved.current)
        guard ordered != saved.queue else { return nil }
        return "[plan] Up Next \(saved.queue.map(name)) after \(name(saved.current)) isn't in plan order "
            + "\(ordered.map(name)) (plan \(groups.plan.groupIDs.count) groups, head \(groups.plan.headEpisodeIDs.count), "
            + "\(groups.plan.afterPlan == .stop ? "stop" : "everything else"))"
    }

    /// Progress and the player's position stay within the episode.
    private func progressViolation() -> String? {
        for episode in store.allEpisodes
        where episode.progress < 0 || episode.progress > (episode.duration ?? .infinity) + 0.001 {
            return "[progress] \(name(episode.id)) is at \(episode.progress)s of \(String(describing: episode.duration))s"
        }
        if let current, position < 0
            || position > (player.playback.duration ?? .infinity) + 0.001 {
            return "[progress] the player is at \(position)s of \(name(current)), "
                + "\(String(describing: player.playback.duration))s long"
        }
        return nil
    }

    /// Continue Listening leaves out played, queued and current episodes; New Releases, the library's new counts and
    /// Catch Up agree with the new-episode rule, which leaves out listened and scheduled episodes.
    private func homeViolation() -> String? {
        let followed = self.followed
        let queued = Set(queue)
        let listening = home.continueListening(in: store, current: current)
        if let wrong = listening.first(where: {
            $0.isPlayed || queued.contains($0.id) || $0.id == current || !followed.contains($0.id.feedID)
        }) {
            return "[home] Continue Listening shows \(name(wrong.id)) (played \(wrong.isPlayed), "
                + "queued \(queued.contains(wrong.id)), current \(wrong.id == current))"
        }
        let candidates = store.allEpisodes.filter {
            followed.contains($0.id.feedID) && $0.isListened && !$0.isPlayed && $0.id != current && !queued.contains($0.id)
        }
        let expected = candidates.sorted {
            ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
        }.prefix(3).map(\.id)
        if listening.map(\.id) != expected {
            return "[home-pool] Continue Listening shows \(listening.map { name($0.id) }), "
                + "the library's most recent unfinished episodes are \(expected.map(name))"
        }
        let fresh = RecentEpisodeRules.newEpisodes(
            store.allEpisodes.filter { followed.contains($0.id.feedID) }, excluding: store.session.scheduledEpisodeIDs,
            followedAt: Dictionary(uniqueKeysWithValues: store.podcasts.compactMap { podcast in
                podcast.followedAt.map { (podcast.feedID, $0) }
            })
        )
        let releases = home.newReleases(in: store)
        for feedID in followed {
            let new = fresh.filter { $0.id.feedID == feedID }
            let summary = store.feedSummaries[feedID]
            let show = feedIDs.firstIndex(of: feedID) ?? -1
            let release = releases.first { $0.podcast.feedID == feedID }
            guard summary?.new == new.count, store.libraryList.recentUnplayedCountByFeed[feedID] ?? 0 == new.count,
                  summary?.newestNew == new.first?.id, release?.episode.id == new.first?.id,
                  release.map({ $0.count == new.count }) ?? true else {
                return "[home] show \(show) has new \(new.map { name($0.id) }), but its summary says "
                    + "\(String(describing: summary)), the library list \(String(describing: store.libraryList.recentUnplayedCountByFeed[feedID])) "
                    + "and New Releases \(release.map { "\(name($0.episode.id)) × \($0.count)" } ?? "nothing")"
            }
            let catchUp = unscheduledCatchUpRun(feedID)
            if summary?.catchUp != catchUp.count {
                return "[home] show \(show)'s catch-up count is \(String(describing: summary?.catchUp)), "
                    + "Catch Up covers \(catchUp.map(name))"
            }
        }
        return nil
    }

    /// Playing another episode puts the unfinished one back in Up Next only if it was started from there, where it
    /// came from: the listener's first (ahead of the plan's sections when there is a plan), an automatic one leading
    /// its plan group. One picked from elsewhere leaves. Its progress is always saved (unless a new listening pass
    /// replaced it).
    private func interruptionViolation(_ interruption: Interruption) -> String? {
        guard current == interruption.target, !interruption.didReachEnd,
              !ProgressRules.isComplete(position: interruption.position, duration: interruption.duration) else { return nil }
        let previous = interruption.previous
        if interruption.fromUpNext {
            if let misplaced = interruptedPlacementViolation(
                previous, isAutomatic: interruption.isAutomatic, isCatchUp: interruption.isCatchUp
            ) {
                return "[interrupted] \(name(previous)) at \(interruption.position)s \(misplaced) in Up Next "
                    + "\(queue.map(name)) after playing \(name(interruption.target))"
            }
            // A remote restart held back while it played applies at the switch, in a new listening pass, and starts
            // it over: only an episode still in the pass it was left in resumes where it stopped.
            let pass = store.episode(id: previous)?.listening.passID
            if queue.contains(previous), pass == interruption.passID {
                interruptedAt[previous] = (interruption.position, pass)
            }
        } else if queue.contains(previous) {
            // An episode picked from outside Up Next comes back only as a catch-up's row (the oldest unplayed since
            // its start, listened to or not) or as a source's own entry (unlistened and wanted).
            let isUnlistened = store.episode(id: previous).map { !RecentEpisodeRules.isListened($0) } ?? false
            let isRow = groups.plan.catchUps.contains { $0.episodeID == previous }
            let isSourcesEntry = groups.plan.automaticEpisodeIDs.contains(previous) && wanted(previous)
            guard isRow || (isUnlistened && isSourcesEntry) else {
                return "[interrupted] \(name(previous)) at \(interruption.position)s, picked from outside Up Next, "
                    + "stayed in Up Next \(queue.map(name)) after playing \(name(interruption.target))"
            }
        }
        let saved = store.episode(id: previous)
        if saved?.listening.passID == interruption.passID, (saved?.progress ?? 0) < interruption.position - 0.001 {
            return "[interrupted] \(name(previous)) left at \(interruption.position)s was saved at "
                + "\(String(describing: saved?.progress))s"
        }
        return nil
    }

    /// What is wrong with where an episode put back in Up Next ended up; nil when it is where the rule puts it.
    private func interruptedPlacementViolation(
        _ previous: EpisodeID, isAutomatic: Bool, isCatchUp: Bool
    ) -> String? {
        let plan = groups.plan
        let laidOut = planner.layout(upcoming: queue)
        if isCatchUp {
            // It becomes the row again, as long as the catch-up lasts and it still qualifies.
            guard let catchUp = plan.catchUps.first(where: { $0.feedID == previous.feedID }) else { return nil }
            let qualifies = store.episode(id: previous).map {
                !$0.isPlayed && ($0.publicationDate ?? .distantPast) >= catchUp.start
            } ?? false
            return !qualifies || queue.contains(previous) ? nil : "isn't the catch-up's row"
        }
        guard isAutomatic else {
            // The listener's own entry goes back to the top: first in the queue, or ahead of the plan's sections.
            let first = plan.groupIDs.isEmpty ? queue.first : laidOut.head.first
            return first == previous ? nil : "isn't first"
        }
        // A source's entry that no source wants after all leaves with the next reconcile.
        if !queue.contains(previous) { return wanted(previous) ? "left although a source still wants it" : nil }
        if laidOut.head.contains(previous) { return "is in the Playing Next head" }
        if let owner = planOwner(of: previous) {
            guard laidOut.groupID(for: previous) == owner else { return "isn't in its plan group" }
            // It leads its group, unless the playing episode's group is the same one and carries on after it.
            let playingOwner = player.playback.identity.flatMap { planOwner(of: $0.episodeID, asUnplayed: true) }
            let first = laidOut.sections.first { $0.groupID == owner }?.items.first
            return playingOwner == owner || first == previous ? nil : "doesn't lead its plan group"
        }
        // Everything else carries on after the playing episode when that is Everything else's too, like a group.
        if plan.playing?.owner == .automatic, let current, planOwner(of: current, asUnplayed: true) == nil { return nil }
        let automatic = Set(plan.automaticEpisodeIDs)
        return laidOut.rest.first { automatic.contains($0) } == previous ? nil : "isn't first among Everything else's"
    }

    /// The plan records the playing episode as started from Up Next exactly when it was.
    private func playingViolation() -> String? {
        let recorded = groups.plan.playing?.episodeID
        guard recorded == startedFromUpNext else {
            return "[playing] the plan records \(name(recorded)) as started from Up Next, it was \(name(startedFromUpNext))"
        }
        return nil
    }

    /// Sources keep Up Next current: every automatic entry is wanted by a source, and every new episode a source
    /// wants, that the listener didn't remove and isn't playing, is queued. Both hold after the reconcile that
    /// follows every action.
    private func sourcesViolation() -> String? {
        let plan = groups.plan
        for id in plan.automaticEpisodeIDs where queue.contains(id) && !wanted(id) {
            return "[sources] \(name(id)) is an automatic entry of Up Next \(queue.map(name)) that no source wants "
                + "(plan \(plan.groupIDs.count) groups, \(plan.afterPlan == .stop ? "stop" : "everything else"))"
        }
        let removed = Set(plan.removedEpisodeIDs)
        let queued = Set(queue)
        for feedID in followed {
            for id in store.feedSummaries[feedID]?.unlistenedRecent ?? []
            where id != current && !queued.contains(id) && !removed.contains(id) && wanted(id) {
                return "[sources] \(name(id)) is new and wanted by a source but isn't in Up Next \(queue.map(name)) "
                    + "(plan \(plan.groupIDs.count) groups, \(plan.afterPlan == .stop ? "stop" : "everything else"))"
            }
        }
        return nil
    }

    /// Each catch-up's row is the oldest unplayed episode since its start (or it waits for the last one to finish
    /// playing), and is queued.
    private func catchUpViolation() -> String? {
        let plan = groups.plan
        for catchUp in plan.catchUps {
            guard let expected = catchUpRow(catchUp) else {
                if plan.playing?.owner == .catchUp(catchUp.feedID) { continue }
                return "[catchup] show \(feedIDs.firstIndex(of: catchUp.feedID) ?? -1)'s catch-up has nothing left to "
                    + "play but is still going"
            }
            guard catchUp.episodeID == expected, queue.contains(expected) else {
                return "[catchup] show \(feedIDs.firstIndex(of: catchUp.feedID) ?? -1)'s row is \(name(catchUp.episodeID)), "
                    + "queued: \(catchUp.episodeID.map(queue.contains) ?? false), the oldest unplayed is \(name(expected)) "
                    + "(Up Next \(queue.map(name)))"
            }
        }
        return nil
    }

    /// Whether a source wants the episode: the first plan group holding its followed podcast must admit it; a podcast
    /// in no plan group is Everything else's while Up Next plays everything else.
    private func wanted(_ id: EpisodeID) -> Bool {
        guard followed.contains(id.feedID), let episode = store.episode(id: id),
              !groups.plan.catchUps.contains(where: { $0.feedID == id.feedID }),
              let guid = store.podcasts.first(where: { $0.feedID == id.feedID })?.podcastGUID else { return false }
        let candidate = GroupCandidate(
            item: id, podcastKey: guid, publicationDate: episode.publicationDate, duration: episode.duration,
            isPlayed: episode.isPlayed, episodeType: episode.episodeType
        )
        let plan = groups.plan
        let planned = plan.groupIDs.compactMap { groups.group(id: $0) }.filter { $0.podcastGUIDs.contains(guid) }
        // A Per podcast limit keeps an episode only among the podcast's newest few, played or not.
        let newest = store.feedSummaries[id.feedID]?.newest ?? []
        func withinLimit(_ limit: Int?) -> Bool { limit.map { newest.prefix($0).contains(id) } ?? true }
        if !planned.isEmpty {
            return planned.contains {
                GroupRules.admits(candidate, rules: $0.rules, now: clock.now)
                    && withinLimit($0.rules.filters.perPodcastLimit)
            }
        }
        return plan.afterPlan == .playEverythingElse
            && GroupRules.admits(candidate, rules: plan.everythingElseRules, now: clock.now)
            && withinLimit(plan.everythingElseRules.filters.perPodcastLimit)
    }

    /// The first plan group that holds the episode's followed podcast and admits it; `asUnplayed` judges it as the
    /// planner judges the playing episode.
    private func planOwner(of episodeID: EpisodeID, asUnplayed: Bool = false) -> UUID? {
        guard let episode = store.episode(id: episodeID),
              let guid = store.podcasts.first(where: { $0.feedID == episodeID.feedID })?.podcastGUID else { return nil }
        let candidate = GroupCandidate(
            item: episodeID, podcastKey: guid, publicationDate: episode.publicationDate, duration: episode.duration,
            isPlayed: asUnplayed ? false : episode.isPlayed, episodeType: episode.episodeType
        )
        return groups.plan.groupIDs.first { id in
            guard let group = groups.group(id: id) else { return false }
            return group.podcastGUIDs.contains(guid) && GroupRules.admits(candidate, rules: group.rules, now: clock.now)
        }
    }

    /// An episode an interruption put back in Up Next resumes where it left off.
    private func resumeViolation(after previous: PlaybackIdentity?, explicitStart: Bool) -> String? {
        guard let identity = player.playback.identity, identity != previous else { return nil }
        let expected = interruptedAt.removeValue(forKey: identity.episodeID)
        guard let expected, !explicitStart, identity.episodeID != previous?.episodeID,
              let episode = store.episode(id: identity.episodeID), !episode.isPlayed,
              episode.listening.passID == expected.passID else { return nil }
        guard abs(position - expected.position) < 0.001 else {
            return "[resume] \(name(identity.episodeID)) interrupted at \(expected.position)s resumed at \(position)s"
        }
        return nil
    }

    /// The player forgets an interrupted episode's position when it leaves Up Next, becomes played, or the player
    /// stops; so does this harness.
    private func forgetInterruptionsTheAppForgot() {
        let queued = Set(queue)
        interruptedAt = interruptedAt.filter { queued.contains($0.key) && store.episode(id: $0.key)?.isPlayed == false }
    }
}

/// A `saveHook` for the verifying reopen, which must not write.
private final class ReopenWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var writes = 0
    var count: Int { lock.withLock { writes } }
    func record() throws { lock.withLock { writes += 1 } }
}

/// The player's clock. It starts at the wall clock, which the library's own writes stamp with, and only moves forward.
private final class ManualClock {
    var now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
}

/// A seeded generator, so a failing sequence replays from its seed.
private struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
