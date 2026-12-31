import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Two-way Up Next with the FeedHouse server's web player, over the real player and planner and a server that keeps
/// the contract: pending ops until a snapshot acknowledges them, one owning device, an epoch.
final class ProxyQueueSyncTests: XCTestCase {
    @MainActor
    private func makeSync(_ app: Harness, _ server: QueueServer, store: GPodderStateStore? = nil,
                          device: String = "phone", generation: UUID = UUID(),
                          syncsGroups: Bool = false, poll: Duration = .seconds(30), firstBackoff: TimeInterval = 30,
                          clock: TestClock = TestClock()) throws -> ProxyQueueSync {
        let sync = ProxyQueueSync(
            library: app.store, controller: app.controller, stateStore: try store ?? makeStateStore(),
            debounce: .milliseconds(20), pollInterval: poll, firstBackoff: firstBackoff, now: { clock.date }
        )
        sync.attach(groups: app.groups, planner: app.planner)
        sync.connect(server, device: device, generation: generation, syncsGroups: syncsGroups)
        return sync
    }

    private func makeStateStore() throws -> GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: makeIsolatedDefaultsSuite(), secrets: NoSecrets(),
                          directory: try makeTemporaryDirectory())
    }

    @MainActor
    func testWebEditsAreReplayedInOrderAndAcknowledgedWithTheirResult() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1], app.tech[2], app.news[1], app.extra[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)

        await sync.sync()
        await server.edit("next", app.news[1], in: app)
        await server.edit("append", app.extra[2], in: app)
        await server.edit("remove", app.tech[2], in: app)
        await server.edit("move", app.extra[1], in: app, before: app.tech[1])
        await sync.sync()

        XCTAssertEqual(app.queue, [app.news[1], app.extra[1], app.tech[1], app.extra[2]])
        let posts = await server.posts
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].episodes.map(\.guid), ["t1", "t2", "n1", "e1"])
        XCTAssertEqual(posts[1].episodes.map(\.guid), ["n1", "e1", "t1", "e2"])
        XCTAssertEqual(posts[1].applied, 4)
        XCTAssertEqual(posts[1].episodes.first?.feed, "https://example.com/news.xml")

        await sync.sync()
        let count = await server.posts.count
        XCTAssertEqual(count, 2, "Nothing changed, nothing is posted")
    }

    @MainActor
    func testMovesLandAheadOfTheirTargetInBothDirectionsAndAtTheEnds() async throws {
        let app = try await Harness.make(self)
        let (one, two, three, four) = (app.tech[1], app.tech[2], app.news[1], app.extra[1])
        app.player.addToQueue([one, two, three, four])

        app.controller.moveQueue(one, before: four)
        XCTAssertEqual(app.queue, [two, three, one, four])
        app.controller.moveQueue(four, before: three)
        XCTAssertEqual(app.queue, [two, four, three, one])
        app.controller.moveQueue(two, before: nil)
        XCTAssertEqual(app.queue, [four, three, one, two])
        app.controller.moveQueue(one, before: four)
        XCTAssertEqual(app.queue, [one, four, three, two])
        app.controller.moveQueue(one, before: app.extra[3])
        XCTAssertEqual(app.queue, [one, four, three, two], "A target that isn't queued moves nothing")
    }

    @MainActor
    func testUnknownEditsAndEpisodesChangeNothingButCountAsApplied() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await sync.sync()

        await server.edit("shuffle", app.tech[1], in: app)
        await server.add(ProxyQueueOp(id: 2, op: "next", feed: "https://example.com/tech.xml", guid: "missing"))
        await sync.sync()

        XCTAssertEqual(app.queue, [app.tech[1]])
        let pending = await server.pending
        let applied = await server.posts.last?.applied
        XCTAssertEqual(applied, 2)
        XCTAssertTrue(pending.isEmpty)
    }

    @MainActor
    func testAppliedEditsAreNotReplayedAfterARelaunchWhenTheAcknowledgementWasLost() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1], app.tech[2]])
        let server = QueueServer()
        let store = try makeStateStore()
        let generation = UUID()
        let first = try makeSync(app, server, store: store, generation: generation)
        await first.sync()
        await server.edit("next", app.news[1], in: app)
        await server.fail(posts: [.server(500)])
        await first.sync()
        first.disconnect()
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1], app.tech[2]])
        // The listener takes the web player's episode out again; the server still offers the edit.
        app.controller.removeQueue(app.news[1])

        await (try makeSync(app, server, store: store, generation: generation)).sync()

        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])
        let pending = await server.pending
        XCTAssertTrue(pending.isEmpty)
    }

    @MainActor
    func testANewEpochStartsCountingAgain() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await sync.sync()
        await server.add(ProxyQueueOp(id: 9, op: "next", feed: "https://example.com/news.xml", guid: "n1"))
        await sync.sync()
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1]])

        await server.reset(epoch: "b")
        await server.add(ProxyQueueOp(id: 1, op: "next", feed: "https://example.com/extra.xml", guid: "e1"))
        await sync.sync()

        XCTAssertEqual(app.queue, [app.extra[1], app.news[1], app.tech[1]])
        let last = await server.posts.last
        XCTAssertEqual(last?.epoch, "b")
        XCTAssertEqual(last?.applied, 1)
    }

    /// Playing a catch-up's row on the web moves the catch-up on, where removing the row ends it.
    @MainActor
    func testAnEpisodePlayedOnTheWebLeavesWithoutEndingItsCatchUp() async throws {
        let app = try await Harness.make(self)
        app.planner.startCatchUp(feedID: app.extra.feedID, from: .distantPast)
        XCTAssertEqual(app.queue, [app.extra[3]])
        let server = QueueServer(owner: "phone")
        let sync = try makeSync(app, server)

        await server.edit("remove", app.extra[3], in: app, reason: "played")
        await sync.sync()
        app.planner.reconcile()
        XCTAssertEqual(app.queue, [app.extra[2]])

        await server.edit("remove", app.extra[2], in: app, reason: "listener")
        await sync.sync()
        app.planner.reconcile()
        XCTAssertEqual(app.queue, [])
        XCTAssertTrue(app.groups.plan.catchUps.isEmpty)
    }

    @MainActor
    func testWithAPlanAWebEditToTheFrontStaysAndTheSnapshotCarriesThePlansOrder() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        let server = QueueServer(owner: "phone")
        let sync = try makeSync(app, server)

        // Extra's e1 would play after the plan; the web asks for it first, and for News's n1 ahead of Tech's t2.
        await server.edit("next", app.extra[1], in: app)
        await server.edit("move", app.news[1], in: app, before: app.tech[2])
        await sync.sync()

        XCTAssertEqual(app.queue, [app.extra[1], app.tech[2], app.news[1]], "The plan keeps its section in place")
        let last = await server.posts.last
        XCTAssertEqual(last?.episodes.map(\.guid), ["e1", "t2", "n1"], "The playing episode isn't in Up Next")
    }

    @MainActor
    func testAnotherDevicesUpNextIsLeftAloneUntilTheListenerTakesItOver() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer(owner: "other phone")
        let sync = try makeSync(app, server)
        await sync.sync()
        XCTAssertEqual(sync.isOwner, false)
        var posts = await server.posts
        XCTAssertTrue(posts.isEmpty)

        await sync.takeOver()

        XCTAssertEqual(sync.isOwner, true)
        XCTAssertFalse(sync.takeoverFailed)
        posts = await server.posts
        XCTAssertEqual(posts.map(\.takeover), [true])
        XCTAssertEqual(posts.first?.episodes.map(\.guid), ["t1"])

        // Taken over by another device: this one stops posting.
        await server.setOwner("other phone")
        app.player.addToQueue(app.tech[2])
        await sync.sync()
        XCTAssertEqual(sync.isOwner, false)
        posts = await server.posts
        XCTAssertEqual(posts.count, 1)
    }

    @MainActor
    func testGroupsAndThePlanAreSharedOnlyWithAServerThatSyncsThem() async throws {
        let app = try await Harness.make(self)
        let group = try XCTUnwrap(app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid, "not followed"]))
        app.planner.addToPlan(group.id)
        app.player.addToQueue(app.news[1])
        app.planner.refresh()
        let plain = QueueServer()
        await (try makeSync(app, plain)).sync()
        let server = QueueServer()
        await (try makeSync(app, server, syncsGroups: true)).sync()

        let withoutGroups = await plain.posts.last
        XCTAssertNil(withoutGroups?.groups)
        XCTAssertNil(withoutGroups?.plan)
        XCTAssertEqual(withoutGroups?.episodes.compactMap(\.group), [])

        let id = group.id.uuidString.lowercased()
        let posted = await server.posts.last
        let post = try XCTUnwrap(posted)
        XCTAssertEqual(post.episodes.map(\.guid), ["t1", "t2", "n1"])
        XCTAssertEqual(post.episodes.map(\.group), [id, id, nil])
        XCTAssertEqual(post.plan?.groups, [id])
        let shared = try XCTUnwrap(post.groups?.first)
        XCTAssertEqual(shared.podcasts, ["https://example.com/tech.xml"], "An unfollowed podcast has no feed to name")
        XCTAssertEqual(shared.lineup.map(\.guid), ["t1", "t2"])
        XCTAssertEqual(shared.count, 2)
        XCTAssertEqual(shared.remaining, 200)
    }

    /// A show only a proxy has is named by its proxied address, and not at all once that proxy is gone.
    @MainActor
    func testAShowOnlyAnotherProxyHasIsLeftOutOfItsGroup() async throws {
        let app = try await Harness.make(self)
        // https://video.example/c1 and /c2
        let proxied = "https://proxy.example/u/t/feed/aHR0cHM6Ly92aWRlby5leGFtcGxlL2Mx.xml"
        var guids = [app.tech.guid]
        for address in [proxied, "https://proxy.example/u/t/feed/aHR0cHM6Ly92aWRlby5leGFtcGxlL2My.xml"] {
            let url = try XCTUnwrap(URL(string: address))
            let feedID = try await app.store.followNew(Podcast(
                requestedURL: url, effectiveURL: url, title: address, provider: "video", episodes: []
            ))
            guids.append(try XCTUnwrap(app.store.storedPodcast(feedID: feedID)).podcastGUID)
        }
        // The connected server lists the first alone, so the second goes back to its web page.
        let generation = UUID()
        _ = try await app.store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: try XCTUnwrap(URL(string: "https://proxy.example")), username: "u", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: GPodderServerKind.standard.rawValue, actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [proxied], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1), activeEpisodeID: nil, at: Date()
        )
        app.groups.createGroup(name: "Mixed", podcastGUIDs: guids)
        app.planner.refresh()
        let server = QueueServer()
        await (try makeSync(app, server, syncsGroups: true)).sync()

        let post = await server.posts.last
        XCTAssertEqual(post?.groups?.first?.podcasts, ["https://example.com/tech.xml", proxied])
    }

    @MainActor
    func testGroupEditsFromTheWebKeepWhatTheWebDoesNotKnowAndAnswerWithTheResult() async throws {
        let app = try await Harness.make(self)
        let kept = try XCTUnwrap(app.groups.createGroup(name: "Old", podcastGUIDs: [app.tech.guid, "not followed"]))
        let gone = try XCTUnwrap(app.groups.createGroup(name: "Gone", podcastGUIDs: [app.extra.guid]))
        let server = QueueServer()
        let sync = try makeSync(app, server, syncsGroups: true)
        await sync.sync()

        let new = UUID()
        let (tech, news) = ("https://example.com/tech.xml", "https://example.com/news.xml")
        // The web player writes UUIDs in either case.
        await server.add(ProxyQueueOp(id: 1, op: "group.create", group: new.uuidString.lowercased(), name: " Web ",
                                      podcasts: [news, "https://example.com/unknown.xml"]))
        await server.add(ProxyQueueOp(id: 2, op: "group.create", group: new.uuidString, name: "Again", podcasts: []))
        await server.add(ProxyQueueOp(id: 3, op: "group.rename", group: kept.id.uuidString, name: "Kept"))
        await server.add(ProxyQueueOp(id: 4, op: "group.rename", group: kept.id.uuidString, name: "  "))
        await server.add(ProxyQueueOp(id: 5, op: "group.add", feed: news, group: kept.id.uuidString))
        await server.add(ProxyQueueOp(id: 6, op: "group.add", feed: news, group: kept.id.uuidString))
        await server.add(ProxyQueueOp(id: 7, op: "group.remove", feed: tech, group: kept.id.uuidString))
        await server.add(ProxyQueueOp(id: 8, op: "group.delete", group: gone.id.uuidString))
        await server.add(ProxyQueueOp(id: 9, op: "group.add", feed: news, group: UUID().uuidString))
        await server.add(ProxyQueueOp(id: 10, op: "plan", groups: [UUID().uuidString, new.uuidString.lowercased()]))
        await sync.sync()

        XCTAssertEqual(app.groups.groups.map(\.name), ["Kept", "Web"])
        XCTAssertEqual(app.groups.group(id: kept.id)?.podcastGUIDs, ["not followed", app.news.guid])
        XCTAssertEqual(app.groups.group(id: new)?.podcastGUIDs, [app.news.guid])
        XCTAssertEqual(app.groups.plan.groupIDs, [new])
        XCTAssertEqual(app.queue, [app.news[1]], "Selecting a group queues what it would play")
        let last = await server.posts.last
        XCTAssertEqual(last?.applied, 10)
        XCTAssertEqual(last?.groups?.last?.lineup.map(\.guid), ["n1"], "The answer already has the new group's lineup")
        XCTAssertEqual(last?.plan?.groups, [new.uuidString.lowercased()])
    }

    /// The web's selection does what tapping the groups does: a group that leaves hands its episodes over.
    @MainActor
    func testAWebPlanReordersSelectsAndDeselectsGroups() async throws {
        let app = try await Harness.make(self)
        let tech = try XCTUnwrap(app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid]))
        let news = try XCTUnwrap(app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid]))
        app.planner.setAfterPlan(.stop)
        app.planner.setPlanGroups([tech.id, news.id])
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.news[1]])
        app.planner.setPlanGroups([news.id, tech.id])
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1], app.tech[2]])

        app.planner.setPlanGroups([news.id])

        XCTAssertEqual(app.queue, [app.news[1], app.tech[1], app.tech[2]])
        XCTAssertEqual(app.groups.plan.automaticEpisodeIDs, [app.news[1]], "Tech's episodes are the listener's now")
    }

    @MainActor
    func testNothingIsPostedWhileTheStoredGroupsCannotBeRead() async throws {
        let app = try await Harness.make(self)
        app.defaults.set(Data("newer format".utf8), forKey: GroupPreferences.groupsKey)
        XCTAssertTrue(app.groups.groupsAreReadOnly)
        let server = QueueServer(owner: "phone")
        await server.edit("next", app.news[1], in: app)

        await (try makeSync(app, server, syncsGroups: true)).sync()

        let posts = await server.posts
        XCTAssertTrue(posts.isEmpty)
        XCTAssertEqual(app.queue, [])
    }

    // MARK: What it costs the server

    /// Playing saves the position every few seconds, and the session is published whole each time.
    @MainActor
    func testProgressAloneAsksNothing() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1], app.tech[2]])
        app.player.playQueued(app.tech[1])
        app.engine.emitPrepared(duration: 100)
        let server = QueueServer()
        let sync = try makeSync(app, server, syncsGroups: true)
        await sync.sync()
        try await settle()
        let before = await server.gets

        for position in [10.0, 40, 70] {
            app.controller.seek(to: position)
            app.engine.emitTime(position)
            try await app.controller.flushPersistence()
            try await settle()
        }

        let after = await server.gets
        XCTAssertEqual(after, before)
        withExtendedLifetime(sync) {}
    }

    @MainActor
    func testTheTimeLeftInAGroupAloneIsNotPosted() async throws {
        let app = try await Harness.make(self)
        app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])
        app.planner.refresh()
        let server = QueueServer()
        let sync = try makeSync(app, server, syncsGroups: true)
        await sync.sync()
        let remaining = await server.posts.last?.groups?.first?.remaining

        // The feed corrects an episode's length: nothing but the time left changes.
        let feed = app.tech.podcast
        let corrected = feed.episodes.map {
            Episode(guid: $0.guid, title: $0.title, enclosureURL: $0.enclosureURL, publicationDate: $0.publicationDate,
                    duration: 250)
        }
        try await app.store.commitFeedRefresh(
            feedID: app.tech.feedID,
            outcome: .modified(Podcast(requestedURL: feed.requestedURL, effectiveURL: feed.effectiveURL,
                                       title: feed.title, episodes: corrected), FeedResponseMetadata()),
            at: Harness.base, alertsAuthorized: false
        )
        app.planner.refresh()
        XCTAssertNotEqual(Int(try XCTUnwrap(app.planner.summaries.values.first).remaining), remaining)
        await sync.sync()

        let count = await server.posts.count
        XCTAssertEqual(count, 1)
    }

    @MainActor
    func testARefusedSignInStopsEveryRequestUntilTheListenerSyncs() async throws {
        let app = try await Harness.make(self)
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await server.fail(gets: [.authentication])

        for _ in 0..<5 { await sync.sync() }
        app.player.addToQueue(app.tech[1])
        try await settle()
        var gets = await server.gets
        XCTAssertEqual(gets, 1)

        await sync.sync(manual: true)
        gets = await server.gets
        XCTAssertEqual(gets, 2)
        XCTAssertEqual(sync.isOwner, true)
    }

    @MainActor
    func testFailuresBackOffFromTheGetAndThePostAndEndWithASuccess() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let clock = TestClock()
        let server = QueueServer()
        let sync = try makeSync(app, server, clock: clock)
        func gets(after seconds: TimeInterval) async -> Int {
            clock.date += seconds
            await sync.sync()
            return await server.gets
        }

        // The server names a time: nothing before it.
        await server.fail(gets: [.retryAfter(statusCode: 429, date: clock.date + 200)])
        var count = await gets(after: 0)
        XCTAssertEqual(count, 1)
        count = await gets(after: 199)
        XCTAssertEqual(count, 1)
        // A failing post counts as well: 60 s after the second failure, 120 s after the third.
        await server.fail(posts: [.server(500), .server(500)])
        count = await gets(after: 1)
        XCTAssertEqual(count, 2)
        count = await gets(after: 59)
        XCTAssertEqual(count, 2)
        count = await gets(after: 1)
        XCTAssertEqual(count, 3)
        count = await gets(after: 119)
        XCTAssertEqual(count, 3)
        count = await gets(after: 1)
        XCTAssertEqual(count, 4)
        let posts = await server.posts.count
        XCTAssertEqual(posts, 1)
        // The success cleared the back-off.
        count = await gets(after: 0)
        XCTAssertEqual(count, 5)
    }

    @MainActor
    func testPollingRunsOnlyWhileTheAppIsActive() async throws {
        let app = try await Harness.make(self)
        let server = QueueServer()
        let sync = try makeSync(app, server, poll: .milliseconds(20))
        try await settle()
        var gets = await server.gets
        XCTAssertEqual(gets, 0)

        sync.setActive(true)
        try await settle()
        gets = await server.gets
        XCTAssertGreaterThan(gets, 2)

        sync.setActive(false)
        try await settle()
        gets = await server.gets
        try await settle()
        let later = await server.gets
        XCTAssertEqual(later, gets)
    }

    // MARK: Races

    @MainActor
    func testEditsInThePostsAnswerAreReplayedAtOnce() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer(owner: "phone")
        let sync = try makeSync(app, server)
        await server.duringNextPost { await server.edit("next", app.news[1], in: app) }

        await sync.sync()

        XCTAssertEqual(app.queue, [app.news[1], app.tech[1]])
        let pending = await server.pending
        let last = await server.posts.last
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(last?.episodes.map(\.guid), ["n1", "t1"])
    }

    @MainActor
    func testAChangeMadeDuringAPostReachesTheServer() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await server.duringNextPost { await MainActor.run { app.player.addToQueue(app.tech[2]) } }

        await sync.sync()
        try await settle()

        let last = await server.posts.last
        XCTAssertEqual(last?.episodes.map(\.guid), ["t1", "t2"])
        withExtendedLifetime(sync) {}
    }

    @MainActor
    func testLosingUpNextBetweenTheGetAndThePostStopsPosting() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await server.fail(posts: [.http(409)])

        await sync.sync()

        XCTAssertEqual(sync.isOwner, false)
        await sync.sync()
        let gets = await server.gets
        XCTAssertEqual(gets, 2, "Not a failure to back off from")
    }

    @MainActor
    func testANewTransportForTheSameAccountIsUsedButKeepsARefusedSignIn() async throws {
        let app = try await Harness.make(self)
        let (old, new) = (QueueServer(), QueueServer())
        let generation = UUID()
        let sync = try makeSync(app, old, generation: generation)
        await old.fail(gets: [.authentication])
        await sync.sync()

        sync.connect(new, device: "phone", generation: generation, syncsGroups: false)
        await sync.sync()
        var newGets = await new.gets
        XCTAssertEqual(newGets, 0, "The same credentials would be refused again")

        await sync.sync(manual: true)
        let oldGets = await old.gets
        newGets = await new.gets
        XCTAssertEqual(oldGets, 1)
        XCTAssertEqual(newGets, 1)
    }

    @MainActor
    func testBackOffEndsWithinFiveMinutesOfALongOutage() async throws {
        let app = try await Harness.make(self)
        let clock = TestClock()
        let server = QueueServer()
        let sync = try makeSync(app, server, clock: clock)
        await server.fail(gets: Array(repeating: .server(502), count: 10))
        for _ in 0..<10 {
            await sync.sync()
            clock.date += 300
        }
        let gets = await server.gets
        XCTAssertEqual(gets, 10)
        await sync.sync()
        XCTAssertEqual(sync.isOwner, true)
    }

    @MainActor
    func testAPostThatFailedInTheBackgroundIsRetried() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server, firstBackoff: 0.03, clock: TestClock(isLive: true))
        await server.fail(posts: [.server(500), .server(500)])

        await sync.sync()
        for _ in 0..<200 {
            if await !server.posts.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let guids = await server.posts.map { $0.episodes.map(\.guid) }
        XCTAssertEqual(guids, [["t1"]])
        withExtendedLifetime(sync) {}
    }

    @MainActor
    func testAFreedQueueIsTakenBackWithoutAChange() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await sync.sync()
        await server.setOwner(nil)

        await sync.sync()
        await sync.sync()

        let count = await server.posts.count
        XCTAssertEqual(count, 2, "Taken back once, then unchanged")
    }

    @MainActor
    func testASyncRightAfterACancelStillRuns() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        async let first: Void = sync.sync()
        await Task.yield()
        sync.cancel()
        await sync.sync()
        await first

        let last = await server.posts.last
        XCTAssertEqual(last?.episodes.map(\.guid), ["t1"])
    }

    /// Longer than the debounce and the persistence behind it.
    @MainActor
    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    @MainActor
    func testALocalChangeIsPostedAfterTheDebounceWithoutASync() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue([app.tech[1]])
        let server = QueueServer()
        let sync = try makeSync(app, server)
        await sync.sync()

        app.player.addToQueue(app.tech[2])
        for _ in 0..<200 {
            if await server.posts.count > 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let last = await server.posts.last
        XCTAssertEqual(last?.episodes.map(\.guid), ["t1", "t2"])
    }
}

/// Read and moved on the main actor only.
private final class TestClock: @unchecked Sendable {
    private let isLive: Bool
    private var fixed = Date(timeIntervalSince1970: 1_780_000_000)
    var date: Date {
        get { isLive ? Date() : fixed }
        set { fixed = newValue }
    }

    init(isLive: Bool = false) { self.isLive = isLive }
}

private actor QueueServer: ProxyQueueTransport {
    private(set) var gets = 0
    private var getFailures: [GPodderError] = []
    private var postFailures: [GPodderError] = []
    private var duringPost: (@Sendable () async -> Void)?
    private(set) var posts: [ProxyQueuePost] = []
    private(set) var pending: [ProxyQueueOp] = []
    private var epoch = "a"
    private var owner: String?
    private var lastID = 0

    init(owner: String? = nil) { self.owner = owner }

    func setOwner(_ device: String?) { owner = device }
    func fail(gets: [GPodderError] = [], posts: [GPodderError] = []) {
        getFailures += gets
        postFailures += posts
    }
    func duringNextPost(_ work: @escaping @Sendable () async -> Void) { duringPost = work }
    func reset(epoch: String) { self.epoch = epoch; pending = []; lastID = 0 }
    func add(_ op: ProxyQueueOp) { pending.append(op); lastID = op.id }

    @MainActor
    func edit(_ kind: String, _ episode: EpisodeID, in app: Harness, before: EpisodeID? = nil,
              reason: String? = nil) async {
        func feed(_ id: EpisodeID) -> String { app.store.podcast(feedID: id.feedID)!.effectiveURL.absoluteString }
        await append(ProxyQueueOp(
            id: 0, op: kind, feed: feed(episode), guid: episode.guid,
            before: before.map { .init(feed: feed($0), guid: $0.guid) }, reason: reason
        ))
    }

    private func append(_ op: ProxyQueueOp) {
        add(ProxyQueueOp(id: lastID + 1, op: op.op, feed: op.feed, guid: op.guid, before: op.before, reason: op.reason))
    }

    func feedhouseQueue(device: String) async throws -> ProxyQueue {
        gets += 1
        if !getFailures.isEmpty { throw getFailures.removeFirst() }
        return ProxyQueue(epoch: epoch, owner: owner == nil || owner == device, claimed: owner == device,
                          ops: owner == device ? pending : [])
    }

    func feedhousePostQueue(_ post: ProxyQueuePost) async throws -> ProxyQueueAnswer {
        if !postFailures.isEmpty { throw postFailures.removeFirst() }
        guard owner == nil || owner == post.device || post.takeover == true else { throw GPodderError.http(409) }
        // Edits made while no device was there to follow them are dropped.
        if owner == nil { pending = [] }
        owner = post.device
        if let work = duringPost {
            duringPost = nil
            await work()
        }
        posts.append(post)
        let applied = post.epoch == epoch ? post.applied : 0
        pending.removeAll { $0.id <= applied }
        return ProxyQueueAnswer(epoch: epoch, ops: pending)
    }
}

private struct NoSecrets: GPodderSecretStoring {
    func value(for key: String) throws -> String? { nil }
    func set(_ value: String, for key: String, thisDeviceOnly: Bool) throws {}
    func removeValue(for key: String) throws {}
    func keys(withPrefix prefix: String) throws -> [String] { [] }
}
