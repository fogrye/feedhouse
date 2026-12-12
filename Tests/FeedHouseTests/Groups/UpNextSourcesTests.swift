import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Up Next's sources against the real library, player, groups and planner: a play-order group and Everything else
/// keep their own entries current and take them back when they stop wanting them, and never touch the listener's.
final class UpNextSourcesTests: XCTestCase {
    // MARK: Groups

    @MainActor
    func testANewEpisodeJoinsItsPlanGroupsSection() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.news[1]])

        let fresh = try await app.refresh(app.news, adding: "n9", daysAfterBase: 1)

        XCTAssertEqual(app.queue, [fresh, app.news[1]])
        XCTAssertEqual(app.planner.layout(upcoming: app.queue).sections.first?.items, [fresh, app.news[1]])
    }

    @MainActor
    func testANewEpisodeOutsideThePlanWaitsInNewReleasesWhileUpNextStops() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        let fresh = try await app.refresh(app.news, adding: "n9", daysAfterBase: 1)

        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])
        XCTAssertEqual(app.store.feedSummaries[app.news.feedID]?.newestNew, fresh)
    }

    @MainActor
    func testPlayEverythingElseBringsNewEpisodesAfterTheListenersOwn() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.planner.setAfterPlan(.playEverythingElse)
        XCTAssertEqual(Set(app.queue), [app.tech[1], app.tech[2], app.news[1], app.extra[1]])
        app.player.addToQueue(app.news[3])

        let fresh = try await app.refresh(app.extra, adding: "x9", daysAfterBase: 1)

        // The group's section, then the listener's own entry, then Everything else's in its rules' order.
        XCTAssertEqual(Array(app.queue.prefix(3)), [app.tech[1], app.tech[2], app.news[3]])
        XCTAssertEqual(Set(app.queue.dropFirst(3)), [app.news[1], app.extra[1], fresh])
        XCTAssertEqual(app.queue.count, 6)
    }

    @MainActor
    func testUnselectingAGroupUnderPlayEverythingElseKeepsItsEpisodesBelowTheRow() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.planner.setAfterPlan(.playEverythingElse)
        let queued = Set(app.queue)

        app.planner.removeFromPlan(group.id)

        XCTAssertEqual(Set(app.queue), queued)
        let layout = app.planner.layout(upcoming: app.queue)
        XCTAssertTrue(layout.sections.isEmpty)
        XCTAssertEqual(layout.rest, app.queue)
    }

    @MainActor
    func testRemovingAGroupsEpisodeKeepsItOutAndMakesItNewAgain() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        app.player.removeQueue(app.tech[1])
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.tech[2]])
        XCTAssertEqual(app.groups.plan.removedEpisodeIDs, [app.tech[1]])
        XCTAssertEqual(app.store.feedSummaries[app.tech.feedID]?.newestNew, app.tech[1])

        // Once it is no longer new, the record goes.
        try await app.store.setPlayed(app.tech[1], isPlayed: true)
        app.planner.reconcile()
        XCTAssertEqual(app.groups.plan.removedEpisodeIDs, [])
        XCTAssertEqual(app.queue, [app.tech[2]])
    }

    @MainActor
    func testPlayingANewerEpisodeKeepsTheOlderOnesQueued() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        let fresh = try await app.refresh(app.tech, adding: [("t8", 1), ("t9", 2)])
        XCTAssertEqual(app.queue, [fresh[1], fresh[0], app.tech[1], app.tech[2]])

        app.player.playQueued(fresh[1])
        app.engine.emitPrepared(duration: 100)
        app.engine.emitTime(10)
        try await app.controller.flushPersistence()
        app.planner.reconcile()

        // t9 is now the newest listened episode, so the older ones are no longer new, but they stay.
        XCTAssertEqual(app.player.playback.identity?.episodeID, fresh[1])
        XCTAssertEqual(app.queue, [fresh[0], app.tech[1], app.tech[2]])
    }

    @MainActor
    func testClearingUpNextDoesNotRefillIt() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)

        app.player.clearQueue()
        app.planner.reconcile()

        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertEqual(Set(app.groups.plan.removedEpisodeIDs), [app.tech[1], app.tech[2]])
    }

    @MainActor
    func testNextEpisodeLeavesAGroupsUnstartedEpisodeOut() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.player.playQueued(app.tech[1])

        app.controller.playNextEpisode()
        app.planner.reconcile()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertEqual(app.groups.plan.removedEpisodeIDs, [app.tech[1]])
    }

    @MainActor
    func testAFilterThatNoLongerAdmitsAnEpisodeTakesItBack() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.player.addToQueue(app.tech[4])
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.tech[4]])

        app.groups.update(group.id) { $0.rules.filters = GroupEpisodeFilters(maximumLength: 50) }
        app.planner.reconcile()

        // Both 100 s episodes the group brought leave; the listener's own stays.
        XCTAssertEqual(app.queue, [app.tech[4]])
    }

    // MARK: Per podcast limit

    @MainActor
    func testLatestOnlyReplacesTheQueuedEpisodeWhenANewerOneArrives() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.groups.update(group.id) { $0.rules.filters.perPodcastLimit = 1 }
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.news[1]])

        let fresh = try await app.refresh(app.news, adding: "n9", daysAfterBase: 1)

        XCTAssertEqual(app.queue, [fresh])
    }

    @MainActor
    func testLatestThreePushesTheOldestOutWhenAFourthArrives() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.groups.update(group.id) { $0.rules.filters.perPodcastLimit = 3 }
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        let first = try await app.refresh(app.tech, adding: "t8", daysAfterBase: 1)
        XCTAssertEqual(app.queue, [first, app.tech[1], app.tech[2]])

        let both = try await app.refresh(app.tech, adding: [("t8", 1), ("t9", 2)])
        XCTAssertEqual(app.queue, [both[1], both[0], app.tech[1]])
    }

    @MainActor
    func testPlayingTheNewestKeepsTheOlderOnesWithinTheLimit() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.groups.update(group.id) { $0.rules.filters.perPodcastLimit = 3 }
        app.planner.addToPlan(group.id)
        let fresh = try await app.refresh(app.tech, adding: [("t8", 1), ("t9", 2)])
        XCTAssertEqual(app.queue, [fresh[1], fresh[0], app.tech[1]])

        app.player.playQueued(fresh[1])
        app.engine.emitPrepared(duration: 100)
        app.engine.emitTime(10)
        try await app.controller.flushPersistence()
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [fresh[0], app.tech[1]])
    }

    @MainActor
    func testUnfollowingTakesBackThePodcastsAutomaticEpisodesAndKeepsTheListeners() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.planner.addToPlan(group.id)
        app.player.addToQueue(app.news[3])
        XCTAssertEqual(Set(app.queue), [app.news[1], app.news[3]])

        try await app.store.unfollow(feedID: app.news.feedID)
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.news[3]])
    }

    // MARK: Everything else

    @MainActor
    func testAnInterruptedEverythingElseEpisodeLeadsTheRest() async throws {
        let app = try await Harness.make(self)
        app.planner.setAfterPlan(.playEverythingElse)
        let order = app.queue
        XCTAssertEqual(Set(order), [app.tech[1], app.tech[2], app.news[1], app.extra[1]])

        // Start the third entry, then another: the one left goes back to lead what Everything else has queued.
        let left = order[2]
        app.player.playQueued(left)
        app.player.playQueued(app.queue[1])

        XCTAssertEqual(app.queue.first, left)
        XCTAssertEqual(app.groups.plan.interruptedEpisodeIDs.first, left)
    }

    // MARK: Catch up

    @MainActor
    private func catchUp(_ app: Harness, on show: Show) throws {
        let start = try XCTUnwrap(app.planner.catchUpStart(for: show.feedID))
        app.planner.startCatchUp(feedID: show.feedID, from: start)
    }

    @MainActor
    func testCatchingUpAPodcastNeverListenedToQueuesOneRowFromItsOldest() async throws {
        let app = try await Harness.make(self)

        try catchUp(app, on: app.extra)

        XCTAssertEqual(app.queue, [app.extra[3]])
        XCTAssertEqual(app.groups.plan.catchUps.first?.episodeID, app.extra[3])
        XCTAssertEqual(app.groups.plan.catchUps.first?.remaining, 2)
    }

    @MainActor
    func testMarkingTheRowPlayedRefillsItInPlace() async throws {
        let app = try await Harness.make(self)
        app.player.addToQueue(app.tech[1])
        try catchUp(app, on: app.extra)
        app.player.addToQueue(app.news[1])
        XCTAssertEqual(app.queue, [app.tech[1], app.extra[3], app.news[1]])

        try await app.store.setPlayed(app.extra[3], isPlayed: true)
        try await app.controller.flushPersistence()
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.tech[1], app.extra[2], app.news[1]])
        XCTAssertEqual(app.groups.plan.catchUps.first?.remaining, 1)
    }

    @MainActor
    func testRemovingTheRowStopsCatchingUp() async throws {
        let app = try await Harness.make(self)
        try catchUp(app, on: app.extra)

        app.player.removeQueue(app.extra[3])
        app.planner.reconcile()

        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertTrue(app.groups.plan.catchUps.isEmpty)
    }

    @MainActor
    func testPlayingTheNewestDoesNotEndCatchUpAndNewEpisodesJoinIt() async throws {
        let app = try await Harness.make(self)
        try catchUp(app, on: app.tech)
        XCTAssertEqual(app.queue, [app.tech[2]])

        app.player.playEpisode(app.tech[1])
        app.planner.reconcile()
        XCTAssertEqual(app.groups.plan.catchUps.first?.episodeID, app.tech[2])
        XCTAssertEqual(app.groups.plan.catchUps.first?.remaining, 0)

        try await app.refresh(app.tech, adding: "t9", daysAfterBase: 1)

        XCTAssertEqual(app.groups.plan.catchUps.first?.episodeID, app.tech[2])
        XCTAssertEqual(app.groups.plan.catchUps.first?.remaining, 1)
        XCTAssertEqual(app.queue, [app.tech[2]])
    }

    @MainActor
    func testNextEpisodeSkipsOneAndCatchUpContinues() async throws {
        let app = try await Harness.make(self)
        try catchUp(app, on: app.extra)
        app.player.playQueued(app.extra[3])
        app.planner.reconcile()
        XCTAssertEqual(app.queue, [app.extra[2]])

        app.controller.playNextEpisode()
        app.planner.reconcile()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[2])
        XCTAssertEqual(app.queue, [app.extra[1]])
        XCTAssertEqual(app.groups.plan.removedEpisodeIDs, [app.extra[3]])
    }

    @MainActor
    func testAnInterruptedCatchUpEpisodeBecomesTheRowAgain() async throws {
        let app = try await Harness.make(self)
        try catchUp(app, on: app.extra)
        app.player.playQueued(app.extra[3])
        app.planner.reconcile()
        XCTAssertEqual(app.queue, [app.extra[2]])

        app.player.playEpisode(app.tech[1])
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.extra[3]])
        XCTAssertEqual(app.groups.plan.catchUps.first?.episodeID, app.extra[3])
        XCTAssertEqual(app.groups.plan.catchUps.first?.remaining, 2)
    }

    @MainActor
    func testCatchUpTakesBackThePodcastsAutomaticEpisodes() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Extra", podcastGUIDs: [app.extra.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.extra[1]])

        try catchUp(app, on: app.extra)

        XCTAssertEqual(app.queue, [app.extra[3]])
    }

    @MainActor
    func testCatchUpEndsWhenNothingUnplayedIsLeft() async throws {
        let app = try await Harness.make(self)
        try catchUp(app, on: app.news)
        XCTAssertEqual(app.queue, [app.news[1]])

        try await app.store.setPlayed(app.news[1], isPlayed: true)
        try await app.controller.flushPersistence()
        app.planner.reconcile()

        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertTrue(app.groups.plan.catchUps.isEmpty)
    }

    // MARK: Upgrading

    @MainActor
    func testAnUpgradedQueueKeepsEveryEpisodeInOrder() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        // A queue in plan order: Tech's section, then the rest.
        let seeded = [app.tech[1], app.tech[2], app.extra[2], app.news[1], app.extra[1]]
        app.player.addToQueue(seeded)
        // What an earlier build stored: no revision, and the "play everything else" it defaulted to.
        app.defaults.set(
            Data(#"{"groupIDs":["\#(group.id.uuidString)"],"afterPlan":"playEverythingElse"}"#.utf8),
            forKey: GroupPreferences.planKey
        )

        // The next launch reads the stored plan and attaches a planner, which reconciles.
        let groups = GroupLibrary(defaults: app.defaults)
        let planner = UpNextPlanner(groups: groups, library: app.store, now: { Harness.base })
        planner.attach(player: app.player, controller: app.controller)
        planner.reconcile()

        XCTAssertEqual(groups.plan.afterPlan, .stop)
        XCTAssertEqual(groups.plan.groupIDs, [group.id])
        XCTAssertEqual(app.queue, seeded)
    }

    // MARK: The listener's own entries

    @MainActor
    func testRemovingTheListenersOwnEpisodeThatAGroupWantsKeepsItOut() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        // Queued before the group was chosen, so it is the listener's, not the group's.
        app.player.addToQueue(app.tech[1])
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        app.player.removeQueue(app.tech[1])
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.tech[2]])
        XCTAssertEqual(app.groups.plan.removedEpisodeIDs, [app.tech[1]])
    }

    @MainActor
    func testClearingUpNextAlsoKeepsOutTheListenersOwnEpisodesAGroupWants() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.player.addToQueue([app.tech[1], app.tech[2]])
        app.planner.addToPlan(group.id)

        app.player.clearQueue()
        app.planner.reconcile()

        XCTAssertTrue(app.queue.isEmpty)
    }

    @MainActor
    func testPlayNextMakesAnAutomaticEntryTheListenersAndKeepsItFirst() async throws {
        let app = try await Harness.make(self)
        app.planner.setAfterPlan(.playEverythingElse)
        XCTAssertGreaterThan(app.queue.count, 1)
        let last = try XCTUnwrap(app.queue.last)

        app.controller.playNext(last)
        app.planner.reconcile()

        XCTAssertEqual(app.queue.first, last)
        XCTAssertFalse(app.groups.plan.automaticEpisodeIDs.contains(last))
    }

    @MainActor
    func testUndoingClearPlayOrderBringsBackAnInterruptedGroupEpisode() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.player.playQueued(app.tech[1])
        app.engine.emitPrepared(duration: 100)
        app.engine.emitTime(10)
        try await app.controller.flushPersistence()
        // Picked from outside Up Next, News interrupts t1, which started from there and goes back into its group.
        app.player.playEpisode(app.news[1])
        app.planner.reconcile()
        XCTAssertEqual(app.queue.first, app.tech[1])

        let previous = try XCTUnwrap(app.planner.clearPlan())
        // Clearing deselects the group; its episodes stay, now the listener's.
        XCTAssertTrue(app.queue.contains(app.tech[1]))
        XCTAssertFalse(app.groups.plan.automaticEpisodeIDs.contains(app.tech[2]))
        app.planner.restorePlan(previous)

        // t1 is started, so no source would bring it again as a new episode; Undo gives both back to the group.
        XCTAssertTrue(app.queue.contains(app.tech[1]))
        XCTAssertTrue(app.queue.contains(app.tech[2]))
        XCTAssertTrue(Set(app.groups.plan.automaticEpisodeIDs).isSuperset(of: [app.tech[1], app.tech[2]]))
    }

    @MainActor
    func testClearingThePlayOrderKeepsEveryEpisodeInUpNextInItsOrder() async throws {
        let app = try await Harness.make(self)
        let tech = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        let news = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.planner.addToPlan(tech.id)
        app.planner.addToPlan(news.id)
        app.player.addToQueue(app.extra[2])
        let queued = app.queue
        XCTAssertEqual(Set(queued), [app.tech[1], app.tech[2], app.news[1], app.extra[2]])

        app.planner.clearPlan()
        app.planner.reconcile()

        XCTAssertEqual(app.queue, queued)
        XCTAssertTrue(app.groups.plan.groupIDs.isEmpty)
        XCTAssertTrue(app.groups.plan.automaticEpisodeIDs.isEmpty)
        // No group brings anything any more: a new Tech episode waits in New Releases.
        let fresh = try await app.refresh(app.tech, adding: "t9", daysAfterBase: 1)
        XCTAssertFalse(app.queue.contains(fresh))
    }

    @MainActor
    func testUnselectingAGroupWhileUpNextStopsKeepsItsEpisodes() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        app.planner.removeFromPlan(group.id)
        app.planner.reconcile()

        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])
        XCTAssertTrue(app.groups.plan.automaticEpisodeIDs.isEmpty)
    }

    @MainActor
    func testFollowingAPodcastDoesntPutItsEpisodesInUpNextButItsNewOnesJoin() async throws {
        let app = try await Harness.make(self)
        app.planner.setAfterPlan(.playEverythingElse)
        let before = app.queue
        let url = URL(string: "https://example.com/fresh.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Fresh",
            episodes: [Episode(guid: "f1", title: "f1", enclosureURL: URL(string: "https://example.com/f1.mp3")!,
                               publicationDate: Harness.base.addingTimeInterval(-86_400), duration: 100)]
        )
        let feedID = try await app.store.followNew(podcast)
        app.planner.reconcile()

        XCTAssertEqual(app.queue, before)
        let show = Show(guid: try XCTUnwrap(app.store.podcast(feedID: feedID)).podcastGUID, feedID: feedID,
                        podcast: podcast, episodes: [EpisodeID(feedID: feedID, guid: "f1")])
        let fresh = try await app.refresh(show, adding: "f2", daysAfterBase: 1)
        XCTAssertTrue(app.queue.contains(fresh))
        XCTAssertFalse(app.queue.contains(show[1]))
        // Once it isn't new, the record of what the podcast had at follow time is forgotten.
        XCTAssertTrue(app.groups.plan.followedEpisodeIDs.isEmpty)
    }

    @MainActor
    func testAGroupStillPlaysWhatAPodcastHadWhenItWasFollowed() async throws {
        let app = try await Harness.make(self)
        app.planner.setAfterPlan(.playEverythingElse)
        let url = URL(string: "https://example.com/fresh.xml")!
        let podcast = Podcast(
            requestedURL: url, effectiveURL: url, title: "Fresh",
            episodes: [Episode(guid: "f1", title: "f1", enclosureURL: URL(string: "https://example.com/f1.mp3")!,
                               publicationDate: Harness.base.addingTimeInterval(-86_400), duration: 100)]
        )
        let feedID = try await app.store.followNew(podcast)
        app.planner.reconcile()
        let guid = try XCTUnwrap(app.store.podcast(feedID: feedID)).podcastGUID

        let group = app.groups.createGroup(name: "Fresh", podcastGUIDs: [guid])!
        app.planner.addToPlan(group.id)

        XCTAssertTrue(app.queue.contains(EpisodeID(feedID: feedID, guid: "f1")))
    }

    // MARK: Upgrading and unreadable groups

    @MainActor
    func testAnUpgradedPlayingEpisodeCountsAsStartedFromUpNext() async throws {
        let app = try await Harness.make(self)
        app.player.playEpisode(app.tech[1])
        app.engine.emitPrepared(duration: 100)
        app.engine.emitTime(10)
        try await app.controller.flushPersistence()
        // What an earlier build stored: no revision, so nothing says where the playing episode came from.
        app.defaults.set(Data(#"{"groupIDs":[]}"#.utf8), forKey: GroupPreferences.planKey)

        let groups = GroupLibrary(defaults: app.defaults)
        XCTAssertTrue(groups.planPredatesOwners)
        let planner = UpNextPlanner(groups: groups, library: app.store, now: { Harness.base })
        planner.attach(player: app.player, controller: app.controller)

        XCTAssertEqual(groups.plan.playing, UpNextPlaying(episodeID: app.tech[1], owner: .listener))
        // Written, so the next launch doesn't claim it again.
        XCTAssertFalse(GroupLibrary(defaults: app.defaults).planPredatesOwners)
    }

    @MainActor
    func testGroupEntriesStayWhileTheStoredGroupsCannotBeRead() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        // A newer build or iCloud stored groups this build can't read: the list is empty, the plan keeps its groups.
        app.defaults.set(Data(#"{"groups":"from a newer build"}"#.utf8), forKey: GroupPreferences.groupsKey)
        let groups = GroupLibrary(defaults: app.defaults)
        XCTAssertTrue(groups.groupsAreReadOnly)
        let planner = UpNextPlanner(groups: groups, library: app.store, now: { Harness.base })
        planner.attach(player: app.player, controller: app.controller)
        planner.reconcile()

        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])
    }
}
