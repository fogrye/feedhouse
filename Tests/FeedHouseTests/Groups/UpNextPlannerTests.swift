import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// The planner against a real in-memory library, player and groups: lineups, the plan's actions, the order the
/// player keeps Up Next in, and where automatic advance stops.
final class UpNextPlannerTests: XCTestCase {
    // MARK: Lineup

    @MainActor
    func testLineupHoldsEachMembersNewEpisodesTakingTurns() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!

        // Tech has t1 and t2 after its newest listened t3; News has n1 after n2.
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[1], app.news[1], app.tech[2]])
    }

    @MainActor
    func testPodcastNeverListenedToContributesOnlyItsNewestEpisode() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Fresh", podcastGUIDs: [app.extra.guid])!

        XCTAssertEqual(app.planner.lineup(for: group.id), [app.extra[1]])
    }

    @MainActor
    func testIncludingPlayedEpisodesAddsEachMembersLatest() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.groups.update(group.id) { $0.rules.playedEpisodes = .include }

        XCTAssertEqual(
            app.planner.lineup(for: group.id),
            [app.tech[1], app.news[1], app.tech[2], app.news[2], app.tech[3], app.news[3], app.tech[4]]
        )
    }

    @MainActor
    func testLineupAppliesTheGroupsFilters() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200], techTypes: ["t2": .trailer])
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[1], app.news[1], app.tech[2]])

        app.groups.update(group.id) { $0.rules.filters = GroupEpisodeFilters(maximumLength: 600) }
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[1], app.news[1]])

        app.groups.update(group.id) { $0.rules.filters = GroupEpisodeFilters(skipsTrailersAndBonus: true) }
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[1], app.news[1]])
    }

    @MainActor
    func testLineupAddsQueuedEpisodesAndLeavesOutThePlayingOne() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!

        // t4 is older than the newest listened episode, so only the queue brings it in.
        app.player.addToQueue(app.tech[4])
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[1], app.news[1], app.tech[2], app.tech[4]])

        app.player.playEpisode(app.tech[1])
        XCTAssertEqual(app.planner.lineup(for: group.id), [app.tech[2], app.news[1], app.tech[4]])
    }

    @MainActor
    func testLineupSkipsPodcastsTheLibraryDoesNotFollow() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Mixed", podcastGUIDs: ["unfollowed-guid", app.news.guid])!

        XCTAssertEqual(app.planner.lineup(for: group.id), [app.news[1]])
        XCTAssertEqual(app.planner.lineup(for: UUID()), [])
    }

    // MARK: Plan actions

    @MainActor
    func testAddingAGroupQueuesItsLineupAndKeepsOtherEpisodesAfterIt() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.player.addToQueue(app.extra[1])

        app.planner.addToPlan(group.id)

        XCTAssertEqual(app.groups.plan.groupIDs, [group.id])
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2], app.extra[1]])
        try await app.controller.flushPersistence()
        XCTAssertEqual(app.store.session.queue, app.queue)
    }

    @MainActor
    func testTogglingAGroupInAndOutKeepsItsEpisodesQueued() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!

        app.planner.togglePlan(group.id)
        XCTAssertEqual(app.planner.planPosition(of: group.id), 0)
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2]])

        app.planner.togglePlan(group.id)
        XCTAssertNil(app.planner.planPosition(of: group.id))
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2]])
    }

    @MainActor
    func testClearingThePlanKeepsEpisodesAndForgetsTheAfterPlanChoice() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)
        app.planner.setAfterPlan(.stop)
        XCTAssertEqual(app.groups.plan, UpNextPlan(groupIDs: [group.id], afterPlan: .stop))

        app.planner.clearPlan()

        XCTAssertEqual(app.groups.plan, UpNextPlan())
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2]])
    }

    @MainActor
    func testUndoingAClearedPlanRestoresItsGroupsStopHeadAndOrder() async throws {
        let app = try await Harness.make(self)
        let tech = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        let news = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.planner.addToPlan(news.id)
        app.planner.addToPlan(tech.id)
        app.planner.setAfterPlan(.stop)
        app.player.playNext(app.extra[1])
        let planned = app.groups.plan
        let order = app.queue
        XCTAssertEqual(planned.headEpisodeIDs, [app.extra[1]])

        let cleared = try XCTUnwrap(app.planner.clearPlan())
        XCTAssertNil(app.planner.clearPlan(), "With no plan there is nothing to undo")
        // Without a plan the listener's own order holds.
        app.player.moveQueue(from: order.count - 1, to: 0)
        XCTAssertNotEqual(app.queue, order)

        app.planner.restorePlan(cleared)

        XCTAssertEqual(app.groups.plan, planned)
        XCTAssertEqual(app.queue, order)
    }

    @MainActor
    func testRemovingTheOnlyGroupLeavesItsEpisodesQueued() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)

        app.planner.removeFromPlan(group.id)

        XCTAssertTrue(app.groups.plan.groupIDs.isEmpty)
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2]])
    }

    @MainActor
    func testPlayFirstPutsTheGroupAheadOfTheOthers() async throws {
        let app = try await Harness.make(self)
        let techGroup = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        let newsGroup = app.groups.createGroup(name: "News", podcastGUIDs: [app.news.guid])!
        app.planner.addToPlan(techGroup.id)
        app.planner.addToPlan(newsGroup.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.news[1]])

        app.planner.playFirst(newsGroup.id)

        XCTAssertEqual(app.groups.plan.groupIDs, [newsGroup.id, techGroup.id])
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1], app.tech[2]])
        try await app.controller.flushPersistence()
        XCTAssertEqual(app.store.session.queue, app.queue)
    }

    @MainActor
    func testPlayNowPlaysTheFirstEpisodeAndKeepsTheRotationGoing() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!

        app.planner.playNow(group.id)

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[1])
        XCTAssertEqual(app.groups.plan.groupIDs, [group.id])
        // News takes its turn before Tech's second episode, as it did before Tech's first started.
        XCTAssertEqual(app.queue, [app.news[1], app.tech[2]])
        XCTAssertEqual(app.planner.layout(upcoming: app.queue).ordered, app.queue)
    }

    @MainActor
    func testPlayNowOfAGroupWithNothingToPlayChangesNothingPlaying() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Empty", podcastGUIDs: [])!

        app.planner.playNow(group.id)

        XCTAssertNil(app.player.playback.identity)
        XCTAssertTrue(app.queue.isEmpty)
    }

    // MARK: Order

    @MainActor
    func testQueueMutationsStayInPlanOrder() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)
        app.player.addToQueue([app.extra[1], app.extra[2]])
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2], app.extra[1], app.extra[2]])

        // Episodes outside the plan keep the order they are given...
        app.player.moveQueue(from: 4, to: 0)
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2], app.extra[2], app.extra[1]])
        // ...and never move ahead of the plan when they are moved, but Play Next is the listener's own choice: it
        // leads, ahead of the plan's sections.
        app.player.playNext(app.extra[3])
        XCTAssertEqual(app.queue, [app.extra[3], app.tech[1], app.news[1], app.tech[2], app.extra[2], app.extra[1]])
        app.player.moveQueue(from: 1, to: 5)
        XCTAssertEqual(app.queue, [app.extra[3], app.tech[1], app.news[1], app.tech[2], app.extra[2], app.extra[1]])

        try await app.controller.flushPersistence()
        XCTAssertEqual(app.store.session.queue, app.queue)
    }

    @MainActor
    func testChangingAGroupsRulesReordersAndPersistsTheQueue() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)

        app.groups.update(group.id) { $0.rules.rotation = .podcastByPodcast }

        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.news[1]])
        try await app.controller.flushPersistence()
        XCTAssertEqual(app.store.session.queue, app.queue)
    }

    @MainActor
    func testAttachingOrdersTheQueueRestoredFromTheLibrary() async throws {
        let app = try await Harness.make(self)
        let techGroup = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.player.addToQueue([app.news[1], app.tech[1]])
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1]])
        app.groups.onPlanOrGroupsChanged = nil
        app.groups.setPlan(UpNextPlan(groupIDs: [techGroup.id]))
        XCTAssertEqual(app.queue, [app.news[1], app.tech[1]])

        app.planner.attach(player: app.player, controller: app.controller)

        XCTAssertEqual(app.queue, [app.tech[1], app.news[1]])
    }

    @MainActor
    func testLayoutSplitsUpNextIntoTheGroupsAndTheRest() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)
        app.player.addToQueue(app.extra[1])

        let layout = app.planner.layout(upcoming: app.queue)

        XCTAssertEqual(layout.sections.map(\.groupID), [group.id])
        XCTAssertEqual(layout.sections.first?.items, [app.tech[1], app.news[1], app.tech[2]])
        XCTAssertEqual(layout.rest, [app.extra[1]])
        XCTAssertEqual(app.planner.remainingDuration(of: app.queue), 300)
    }

    // MARK: Reads

    @MainActor
    func testPlayingFromNamesTheFirstPlanGroupTheEpisodeBelongsTo() async throws {
        let app = try await Harness.make(self)
        let morning = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        let fresh = app.groups.createGroup(name: "Fresh", podcastGUIDs: [app.extra.guid])!
        app.player.playEpisode(app.tech[1])
        await settle()
        XCTAssertNil(app.planner.playingFromGroupName)

        app.planner.addToPlan(morning.id)
        await settle()
        XCTAssertEqual(app.planner.playingFromGroupName, "Morning")

        app.player.playEpisode(app.extra[1])
        await settle()
        XCTAssertNil(app.planner.playingFromGroupName)

        app.planner.addToPlan(fresh.id)
        await settle()
        XCTAssertEqual(app.planner.playingFromGroupName, "Fresh")
    }

    @MainActor
    func testSummariesCacheEachGroupsLineupAndFollowTheQueue() async throws {
        let app = try await Harness.make(self)
        let morning = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        let empty = app.groups.createGroup(name: "Empty", podcastGUIDs: [])!
        await settle()

        XCTAssertEqual(
            app.planner.summaries[morning.id], GroupPlaySummary(count: 3, remaining: 300, nextPodcastTitle: "Tech")
        )
        XCTAssertEqual(app.planner.summaries[empty.id], GroupPlaySummary(count: 0, remaining: 0, nextPodcastTitle: nil))

        // Playing Tech's newest leaves the group two episodes, and Tech's second now leads.
        app.player.playEpisode(app.tech[1])
        await settle()
        XCTAssertEqual(
            app.planner.summaries[morning.id], GroupPlaySummary(count: 2, remaining: 200, nextPodcastTitle: "Tech")
        )

        app.groups.update(morning.id) { $0.podcastGUIDs = [app.news.guid] }
        await settle()
        XCTAssertEqual(
            app.planner.summaries[morning.id], GroupPlaySummary(count: 1, remaining: 100, nextPodcastTitle: "News")
        )

        app.groups.deleteGroup(empty.id)
        await settle()
        XCTAssertNil(app.planner.summaries[empty.id])
    }

    @MainActor
    func testRemainingDurationCountsKnownDurationsLessProgress() async throws {
        let app = try await Harness.make(self)

        XCTAssertEqual(app.planner.remainingDuration(of: []), 0)
        // Extra's episodes have no known duration.
        XCTAssertEqual(app.planner.remainingDuration(of: [app.tech[1], app.extra[1], app.news[1]]), 200)
    }

    @MainActor
    func testStopsBeforeOnlyWhenTheListenerChoseToStopAndTheEpisodeIsOutsideThePlan() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        let upcoming = [app.tech[1], app.news[1]]
        XCTAssertFalse(app.planner.stopsBefore(app.news[1], upcoming: upcoming, playing: nil))

        app.planner.addToPlan(group.id)
        XCTAssertFalse(app.planner.stopsBefore(app.news[1], upcoming: upcoming, playing: nil))

        app.planner.setAfterPlan(.stop)
        XCTAssertFalse(app.planner.stopsBefore(app.tech[1], upcoming: upcoming, playing: nil))
        XCTAssertTrue(app.planner.stopsBefore(app.news[1], upcoming: upcoming, playing: nil))
        XCTAssertEqual(app.planner.order(upcoming, playing: nil), upcoming)
        XCTAssertEqual(app.planner.order([app.news[1], app.tech[1]], playing: nil), upcoming)
    }

    @MainActor
    func testStopsBeforeNeverStopsAtAnEpisodeTheListenerPlacedNext() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.planner.setAfterPlan(.stop)
        app.planner.placedNext(app.news[1])

        let upcoming = [app.news[1], app.tech[1], app.extra[1]]
        XCTAssertFalse(app.planner.stopsBefore(app.news[1], upcoming: upcoming, playing: nil))
        XCTAssertFalse(app.planner.stopsBefore(app.tech[1], upcoming: upcoming, playing: nil))
        XCTAssertTrue(app.planner.stopsBefore(app.extra[1], upcoming: upcoming, playing: nil))
        XCTAssertEqual(
            app.planner.order([app.extra[1], app.tech[1], app.news[1]], playing: nil),
            [app.news[1], app.tech[1], app.extra[1]]
        )
    }

    // MARK: Stopping after the plan

    @MainActor
    func testStopAfterThePlanStopsAtTheLastPlanEpisodeAndKeepsTheRestQueued() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[1])
        XCTAssertEqual(app.queue, [app.tech[2], app.news[1]])

        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        XCTAssertEqual(app.queue, [app.news[1]])

        app.endCurrentEpisode()
        XCTAssertNil(app.player.playback.identity)
        XCTAssertEqual(app.player.playback.state, .idle)
        XCTAssertEqual(app.queue, [app.news[1]])
        try await app.controller.flushPersistence()
        XCTAssertNil(app.store.session.current)
        XCTAssertEqual(app.store.session.queue, [app.news[1]])
    }

    @MainActor
    func testStopAfterThePlanAlsoStopsWhenTheCurrentEpisodeIsMarkedPlayed() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])

        try await app.store.setPlayed(app.tech[2], isPlayed: true)

        XCTAssertNil(app.player.playback.identity)
        XCTAssertEqual(app.queue, [app.news[1]])
    }

    @MainActor
    func testPlayingEverythingElseContinuesPastThePlan() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)

        app.endCurrentEpisode()
        app.endCurrentEpisode()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
        XCTAssertTrue(app.queue.isEmpty)
    }

    @MainActor
    func testSkippingForwardFromAPausedEndStillLeavesThePlan() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])

        // The sleep timer pauses at the end of Tech's last plan episode.
        app.player.setSleepEndOfEpisode()
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.state, .paused)
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])

        app.player.skipForward()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
    }

    // MARK: Rotation

    /// All three podcasts in one group that includes played episodes, with both episodes of each queued: t1 t2, n1 n2
    /// and x1 x2, whose newest is number 1.
    @MainActor
    private func threePodcastPlan(
        _ app: Harness, rotation: GroupRotation, order: GroupEpisodeOrder = .newestFirst
    ) {
        let group = app.groups.createGroup(name: "All", podcastGUIDs: [app.tech.guid, app.news.guid, app.extra.guid])!
        app.groups.update(group.id) {
            $0.rules = GroupPlaybackRules(episodeOrder: order, rotation: rotation, playedEpisodes: .include)
        }
        app.player.addToQueue([app.tech[1], app.news[1], app.extra[1], app.tech[2], app.news[2], app.extra[2]])
        app.groups.setPlan(UpNextPlan(groupIDs: [group.id]))
    }

    @MainActor
    func testOnePerPodcastKeepsTakingTurnsAsEpisodesEnd() async throws {
        let app = try await Harness.make(self)
        threePodcastPlan(app, rotation: .onePerPodcast)
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.extra[1], app.tech[2], app.news[2], app.extra[2]])

        app.player.playQueued(app.tech[1])
        XCTAssertEqual(app.queue, [app.news[1], app.extra[1], app.tech[2], app.news[2], app.extra[2]])

        // The rotation carries on after the podcast that just played instead of starting over with Tech.
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
        XCTAssertEqual(app.queue, [app.extra[1], app.tech[2], app.news[2], app.extra[2]])

        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[1])
        XCTAssertEqual(app.queue, [app.tech[2], app.news[2], app.extra[2]])

        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        XCTAssertEqual(app.queue, [app.news[2], app.extra[2]])
    }

    @MainActor
    func testOnePerPodcastOldestFirstKeepsTakingTurnsAsEpisodesEnd() async throws {
        let app = try await Harness.make(self)
        // A played episode restarts through an asynchronous replay selection that `endCurrentEpisode` doesn't wait
        // for; this test is about the rotation, so every episode it plays is unplayed.
        try await app.store.setPlayed(app.news[2], isPlayed: false)
        threePodcastPlan(app, rotation: .onePerPodcast, order: .oldestFirst)
        XCTAssertEqual(app.queue, [app.tech[2], app.news[2], app.extra[2], app.tech[1], app.news[1], app.extra[1]])

        app.player.playQueued(app.tech[2])
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[2])
        XCTAssertEqual(app.queue, [app.extra[2], app.tech[1], app.news[1], app.extra[1]])

        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[2])
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.extra[1]])
    }

    @MainActor
    func testPodcastByPodcastContinuesWithTheRestOfThePlayingPodcast() async throws {
        let app = try await Harness.make(self)
        threePodcastPlan(app, rotation: .podcastByPodcast)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.news[1], app.news[2], app.extra[1], app.extra[2]])

        // Starting News's episode carries on with News, then the podcasts after it, then the ones before.
        app.player.playQueued(app.news[1])

        XCTAssertEqual(app.queue, [app.news[2], app.extra[1], app.extra[2], app.tech[1], app.tech[2]])
    }

    @MainActor
    func testByReleaseDateIgnoresWhichPodcastIsPlaying() async throws {
        let app = try await Harness.make(self)
        threePodcastPlan(app, rotation: .byReleaseDate)

        app.player.playQueued(app.news[1])

        XCTAssertEqual(app.queue, [app.tech[1], app.extra[1], app.tech[2], app.news[2], app.extra[2]])
    }

    // MARK: A queue the data left behind

    /// Tech's t2 (1 200 s) stops fitting the group's 10 minute limit while Up Next is still in the order it had:
    /// the same as a "past week" window passing or a refresh filling in a duration, which reorder nothing by
    /// themselves. Fresh, the plan is n1 and then t2 outside it; the stored queue says t2 then n1.
    @MainActor
    private func stalePlan(_ app: Harness, afterPlan: AfterPlan) {
        let group = app.groups.createGroup(name: "Mix", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.groups.update(group.id) { $0.rules.rotation = .podcastByPodcast }
        app.planner.addToPlan(group.id)
        app.planner.setAfterPlan(afterPlan)
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.news[1]])
        app.player.playQueued(app.tech[1])
        app.groups.onPlanOrGroupsChanged = nil
        app.groups.update(group.id) { $0.rules.filters = GroupEpisodeFilters(maximumLength: 600) }
        XCTAssertEqual(app.queue, [app.tech[2], app.news[1]])
    }

    @MainActor
    func testAdvancingFollowsThePlanWhenTheQueuedOrderIsStale() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200])
        stalePlan(app, afterPlan: .playEverythingElse)

        app.endCurrentEpisode()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
        XCTAssertEqual(app.queue, [app.tech[2]])
    }

    @MainActor
    func testStopAfterThePlanDoesNotStopEarlyWhenTheQueuedOrderIsStale() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200])
        stalePlan(app, afterPlan: .stop)

        app.endCurrentEpisode()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
        XCTAssertEqual(app.queue, [app.tech[2]])
        app.endCurrentEpisode()
        XCTAssertNil(app.player.playback.identity)
        XCTAssertEqual(app.queue, [app.tech[2]])
    }

    @MainActor
    func testMarkingPlayedDoesNotStopEarlyWhenTheQueuedOrderIsStale() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200])
        stalePlan(app, afterPlan: .stop)

        try await app.store.setPlayed(app.tech[1], isPlayed: true)

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.news[1])
        XCTAssertEqual(app.queue, [app.tech[2]])
    }

    @MainActor
    func testAListeningChangePutsAStaleQueueBackInPlanOrder() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200])
        stalePlan(app, afterPlan: .stop)

        try await app.store.setPlayed(app.tech[4], isPlayed: true)

        XCTAssertEqual(app.queue, [app.news[1], app.tech[2]])
    }

    @MainActor
    func testReorderingRestoresPlanOrderWhenTheAppBecomesActive() async throws {
        let app = try await Harness.make(self, techDurations: ["t2": 1_200])
        stalePlan(app, afterPlan: .stop)

        app.controller.reorderQueue()

        XCTAssertEqual(app.queue, [app.news[1], app.tech[2]])
        try await app.controller.flushPersistence()
        XCTAssertEqual(app.store.session.queue, app.queue)
    }

    // MARK: Playing Next

    @MainActor
    func testPlayNextWithAPlanStaysFirstAndPlaysNext() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)

        app.player.playNext(app.extra[1])

        XCTAssertEqual(app.queue, [app.extra[1], app.tech[2], app.news[1]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])
        let layout = app.planner.layout(upcoming: app.queue)
        XCTAssertEqual(layout.head, [app.extra[1]])
        XCTAssertEqual(layout.sections.first?.items, [app.tech[2]])
        XCTAssertEqual(layout.rest, [app.news[1]])

        app.endCurrentEpisode()

        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[1])
        XCTAssertEqual(app.queue, [app.tech[2], app.news[1]])
    }

    @MainActor
    func testTheLatestPlayNextComesFirst() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)

        app.player.playNext(app.extra[1])
        app.player.playNext(app.news[1])

        XCTAssertEqual(app.queue, [app.news[1], app.extra[1], app.tech[2]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.news[1], app.extra[1]])
    }

    @MainActor
    func testStopAfterThePlanNeverStopsBeforeAnEpisodePlacedNext() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        app.player.playNext(app.extra[1])

        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[1])
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        app.endCurrentEpisode()

        XCTAssertNil(app.player.playback.identity)
        XCTAssertEqual(app.queue, [app.news[1]])
    }

    @MainActor
    func testAnInterruptedEpisodeRejoinsItsGroupBehindTheEpisodePlacedNext() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        app.player.playNext(app.extra[1])
        XCTAssertEqual(app.queue, [app.extra[1], app.tech[2], app.news[1]])

        // t1 goes back into Tech, which it leads, rather than ahead of the episode placed next.
        app.player.playQueued(app.news[1])

        XCTAssertEqual(app.queue, [app.extra[1], app.tech[1], app.tech[2]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])
        XCTAssertEqual(app.groups.plan.interruptedEpisodeIDs, [app.tech[1]])
    }

    @MainActor
    func testAnInterruptedEpisodeGoesFirstAmongTheRestWhenThePlanPlaysEverythingElse() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.player.addToQueue(app.extra[1])
        app.player.playQueued(app.news[1])
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.extra[1]])

        // News's n1 is in no plan group: it goes first among the rest, after Tech.
        app.player.playQueued(app.tech[2])

        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.extra[1]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])
        let layout = app.planner.layout(upcoming: app.queue)
        XCTAssertEqual(layout.sections.first?.items, [app.tech[1]])
        XCTAssertEqual(layout.rest, [app.news[1], app.extra[1]])
    }

    /// The bug on the device: interrupting the last queued episode of a chosen group left the group's chip on with
    /// nothing in it while the episode waited among the rest.
    @MainActor
    func testAnInterruptedEpisodeStaysInItsGroupEvenAsItsLastEpisode() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        app.player.addToQueue(app.extra[1])
        XCTAssertEqual(app.queue, [app.news[1], app.extra[1]])

        // t2 is the last of Tech: it goes back into Tech, which still has it to play, ahead of the rest.
        app.player.playQueued(app.extra[1])

        XCTAssertEqual(app.queue, [app.tech[2], app.news[1]])
        let layout = app.planner.layout(upcoming: app.queue)
        XCTAssertEqual(layout.sections.first?.items, [app.tech[2]])
        XCTAssertEqual(layout.rest, [app.news[1]])
        XCTAssertTrue(app.planner.lineup(for: app.groups.plan.groupIDs[0]).contains(app.tech[2]),
                      "Tech's count includes it")

        // Played again to the end, it is forgotten.
        app.player.playQueued(app.tech[2])
        app.endCurrentEpisode()
        XCTAssertEqual(app.groups.plan.interruptedEpisodeIDs, [])
    }

    @MainActor
    func testWhenThePlanStopsAnInterruptedEpisodeOutsideItLeavesAndOneOfAPlanGroupStays() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .stop)
        app.player.playQueued(app.news[1])
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2]])

        // News's n1 is outside the plan, and nothing plays after it.
        app.player.playQueued(app.tech[2])
        XCTAssertEqual(app.queue, [app.tech[1]])

        // t2 is Tech's: it stays in Tech, though nothing else of Tech is queued once t1 plays.
        app.player.playQueued(app.tech[1])
        XCTAssertEqual(app.queue, [app.tech[2]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])
        XCTAssertEqual(app.groups.plan.interruptedEpisodeIDs.first, app.tech[2])
    }

    /// One per podcast would start the group over at its first podcast; the interrupted episode leads it instead,
    /// so the group resumes where the listener left it.
    @MainActor
    func testAGroupResumesWithItsInterruptedEpisode() async throws {
        let app = try await Harness.make(self)
        let group = app.groups.createGroup(name: "Morning", podcastGUIDs: [app.tech.guid, app.news.guid])!
        app.planner.addToPlan(group.id)
        XCTAssertEqual(app.queue, [app.tech[1], app.news[1], app.tech[2]])
        app.player.addToQueue(app.extra[1])
        app.player.playQueued(app.news[1])
        XCTAssertEqual(app.queue, [app.tech[1], app.tech[2], app.extra[1]])

        app.player.playQueued(app.extra[1])

        XCTAssertEqual(app.queue, [app.news[1], app.tech[1], app.tech[2]])
        XCTAssertEqual(app.groups.plan.interruptedEpisodeIDs, [app.news[1]])
    }

    @MainActor
    func testTheHeadForgetsEpisodesThatAreNoLongerQueued() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.player.playNext(app.extra[1])
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[1])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])

        // Playing extra's episode left the head; the next placement writes the plan without it.
        app.player.playNext(app.news[1])

        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.news[1]])
        XCTAssertEqual(app.queue, [app.news[1], app.tech[2]])
    }

    @MainActor
    func testClearingThePlanDropsTheHeadAndWithoutAPlanNothingIsPlacedNext() async throws {
        let app = try await Harness.make(self)
        app.player.playNext(app.extra[1])
        XCTAssertEqual(app.groups.plan, UpNextPlan())

        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.player.playNext(app.news[1])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.news[1]])

        app.planner.clearPlan()

        XCTAssertEqual(app.groups.plan, UpNextPlan())
        XCTAssertEqual(app.planner.layout(upcoming: app.queue).head, [])
    }

    @MainActor
    func testAnEpisodeRemovedFromUpNextLeavesTheHeadAndComesBackInItsPlace() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.player.playNext(app.extra[1])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])

        app.player.removeQueue(app.extra[1])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])

        app.player.addToQueue(app.extra[1])
        XCTAssertEqual(app.queue, [app.tech[2], app.news[1], app.extra[1]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])
    }

    @MainActor
    func testAnEpisodePlayedToTheEndLeavesTheHead() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.player.playNext(app.extra[1])
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.extra[1])
        app.endCurrentEpisode()
        XCTAssertEqual(app.player.playback.identity?.episodeID, app.tech[2])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])

        app.player.addToQueue(app.extra[1])

        XCTAssertEqual(app.queue, [app.news[1], app.extra[1]])
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])
    }

    @MainActor
    func testTheHeadIsOnlyWrittenWhenItChanges() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        app.player.playNext(app.extra[1])
        var writes = 0
        app.groups.onPlanOrGroupsChanged = { writes += 1 }

        app.player.addToQueue(app.extra[2])
        app.player.removeQueue(app.extra[2])

        XCTAssertEqual(writes, 0)
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])
    }

    @MainActor
    func testAttachingForgetsHeadEpisodesThatAreNoLongerQueued() async throws {
        let app = try await Harness.make(self)
        try await app.playTechPlan(afterPlan: .playEverythingElse)
        var plan = app.groups.plan
        plan.headEpisodeIDs = [app.extra[1]]
        app.groups.setPlan(plan)
        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [app.extra[1]])

        // The next launch restores the plan and the queue, then attaches the planner.
        app.planner.attach(player: app.player, controller: app.controller)

        XCTAssertEqual(app.groups.plan.headEpisodeIDs, [])
    }

    @MainActor
    func testThePlayingPodcastKeepsOneTurnWhenANewerEpisodeOfItIsQueued() async throws {
        let app = try await Harness.make(self)
        threePodcastPlan(app, rotation: .onePerPodcast)

        // n2 plays while the newer n1 is still queued: n2 is News's turn, so Extra comes next, not n1.
        app.player.playQueued(app.news[2])

        XCTAssertEqual(app.queue, [app.extra[1], app.tech[1], app.news[1], app.extra[2], app.tech[2]])
    }


    @MainActor
    private func settle() async {
        for _ in 0 ..< 10 { await Task.yield() }
    }
}

// MARK: - Fixture

/// A podcast the harness followed, its episodes newest first: `show[1]` is the newest.
private struct Show {
    let guid: String
    let episodes: [EpisodeID]
    subscript(number: Int) -> EpisodeID { episodes[number - 1] }
}

/// Followed podcasts Tech (t1…t4), News (n1…n3) and Extra (x1…x3, durations unknown), each episode 100 s long and a
/// day older than the one before. The newest listened episodes are Tech's t3 and News's n2.
@MainActor
private struct Harness {
    let store: LibraryStore
    let engine: ManualPlaybackEngine
    let controller: PlaybackController
    let player: PlayerProxy
    let groups: GroupLibrary
    let planner: UpNextPlanner
    let tech: Show
    let news: Show
    let extra: Show

    static let base = Date(timeIntervalSince1970: 1_780_000_000)

    static func make(
        _ test: XCTestCase, techDurations: [String: TimeInterval] = [:], techTypes: [String: EpisodeType] = [:]
    ) async throws -> Harness {
        let store = try await LibraryStore.open(inMemory: true)
        func follow(_ slug: String, count: Int, duration: TimeInterval?,
                    durations: [String: TimeInterval] = [:], types: [String: EpisodeType] = [:]) async throws -> Show {
            let url = URL(string: "https://example.com/\(slug).xml")!
            let guids = (1...count).map { "\(slug.prefix(1))\($0)" }
            let podcast = Podcast(
                requestedURL: url, effectiveURL: url, title: slug.capitalized,
                episodes: guids.enumerated().map { index, guid in
                    Episode(
                        guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                        publicationDate: base.addingTimeInterval(-Double(index + 1) * 86_400),
                        duration: durations[guid] ?? duration, episodeType: types[guid]
                    )
                }
            )
            let feedID = try await store.followNew(podcast)
            let stored = try XCTUnwrap(store.podcasts.first { $0.feedID == feedID })
            return Show(guid: stored.podcastGUID, episodes: guids.map { EpisodeID(feedID: feedID, guid: $0) })
        }
        let tech = try await follow("tech", count: 4, duration: 100, durations: techDurations, types: techTypes)
        let news = try await follow("news", count: 3, duration: 100)
        let extra = try await follow("extra", count: 3, duration: nil)
        try await store.setPlayed(tech[3], isPlayed: true)
        try await store.setPlayed(news[2], isPlayed: true)

        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let groups = GroupLibrary(defaults: try test.makeIsolatedDefaults())
        let planner = UpNextPlanner(groups: groups, library: store, now: { base })
        planner.attach(player: player, controller: controller)
        return Harness(
            store: store, engine: engine, controller: controller, player: player, groups: groups,
            planner: planner, tech: tech, news: news, extra: extra
        )
    }

    var queue: [EpisodeID] { player.queue.map(\.episodeID) }

    /// Tech as the only plan group with News's n1 waiting outside it, playing from t1.
    func playTechPlan(afterPlan: AfterPlan) async throws {
        let group = groups.createGroup(name: "Tech", podcastGUIDs: [tech.guid])!
        planner.addToPlan(group.id)
        player.addToQueue(news[1])
        planner.setAfterPlan(afterPlan)
        XCTAssertEqual(queue, [tech[1], tech[2], news[1]])
        player.playQueued(tech[1])
    }

    /// The engine reports the end of the current episode.
    func endCurrentEpisode() {
        engine.emitPrepared(duration: 100)
        engine.emitEnded(position: 100)
    }
}
