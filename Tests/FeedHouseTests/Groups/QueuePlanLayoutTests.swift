import XCTest
@testable import FeedHouse
import FeedHouseCore

@MainActor
final class QueuePlanLayoutTests: XCTestCase {
    /// Tech as the only plan group, News's n1 added by the listener, nothing playing.
    private func techPlan(_ app: Harness, afterPlan: AfterPlan) -> PodcastGroup {
        let group = app.groups.createGroup(name: "Tech", podcastGUIDs: [app.tech.guid])!
        app.planner.addToPlan(group.id)
        app.player.addToQueue(app.news[1])
        app.planner.setAfterPlan(afterPlan)
        return group
    }

    private func layout(_ app: Harness, _ viewModel: QueueViewModel) -> QueuePlanLayout {
        viewModel.planLayout(queue: app.player.queue, groups: app.groups, planner: app.planner)
    }

    // MARK: Layout

    func testStopKeepsTheListenersOwnRowsAndCountsThemAll() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .stop)
        let viewModel = QueueViewModel()

        let layout = layout(app, viewModel)

        XCTAssertEqual(layout.sections[0].entries.map(\.id), [app.tech[1], app.tech[2]])
        XCTAssertEqual(layout.own.map(\.id), [app.news[1]])
        XCTAssertTrue(layout.automatic.isEmpty)
        XCTAssertEqual(layout.ownOrder, 2)
        XCTAssertEqual(layout.total, 3)
        XCTAssertTrue(viewModel.subtitle(layout: layout).hasPrefix("3 episodes"))
        XCTAssertEqual(viewModel.thenRowMode(layout: layout, groups: app.groups), .afterOwn)
    }

    func testPlayingEverythingElseAddsItsRowsAfterTheListenersOwn() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .playEverythingElse)

        let layout = layout(app, QueueViewModel())

        XCTAssertEqual(layout.own.map(\.id), [app.news[1]])
        XCTAssertEqual(layout.automatic.map(\.id), [app.extra[1]])
        XCTAssertEqual(layout.automaticOrder, 3)
        XCTAssertEqual(layout.automaticTitle, "Everything else")
    }

    func testWithoutAPlayOrderTheAppsRowsAreNewEpisodes() async throws {
        let app = try await Harness.make(self)
        app.planner.setAfterPlan(.playEverythingElse)
        app.player.addToQueue(app.news[3])

        let layout = layout(app, QueueViewModel())

        XCTAssertEqual(layout.own.map(\.id), [app.news[3]])
        XCTAssertEqual(layout.automatic.count, 4)
        XCTAssertTrue(layout.showsOwnershipHeaders)
        XCTAssertEqual(layout.automaticTitle, "New episodes")
        XCTAssertNil(layout.ownOrder)
        XCTAssertNil(layout.automaticOrder)

        app.planner.setAfterPlan(.stop)
        let stopped = self.layout(app, QueueViewModel())
        XCTAssertTrue(stopped.automatic.isEmpty)
        XCTAssertFalse(stopped.showsOwnershipHeaders)
    }

    // MARK: Undo

    func testUndoPutsARemovedRowBackWhereItWasWithItsOwner() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .stop)
        let viewModel = QueueViewModel()
        let before = app.queue
        XCTAssertTrue(app.groups.plan.automaticEpisodeIDs.contains(app.tech[2]))

        viewModel.remove(app.tech[2], player: app.player, planner: app.planner)
        XCTAssertFalse(app.queue.contains(app.tech[2]))
        XCTAssertEqual(viewModel.undoMessage, "Removed from Up Next")
        viewModel.undo(planner: app.planner)

        XCTAssertEqual(app.queue, before)
        XCTAssertTrue(app.groups.plan.automaticEpisodeIDs.contains(app.tech[2]))
        XCTAssertFalse(app.groups.plan.removedEpisodeIDs.contains(app.tech[2]))
    }

    func testUndoAfterClearingBringsBackEveryRow() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .stop)
        let viewModel = QueueViewModel()
        let before = app.queue
        let automatic = app.groups.plan.automaticEpisodeIDs

        viewModel.clearUpNext(player: app.player, planner: app.planner)
        XCTAssertEqual(app.queue, [])
        XCTAssertEqual(viewModel.undoMessage, "Up Next cleared")
        viewModel.undo(planner: app.planner)

        XCTAssertEqual(app.queue, before)
        XCTAssertEqual(app.groups.plan.automaticEpisodeIDs, automatic)
    }

    func testRowsQueuedAfterAClearFollowTheRestoredOnes() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .stop)
        let viewModel = QueueViewModel()
        let before = app.queue

        viewModel.clearUpNext(player: app.player, planner: app.planner)
        app.player.addToQueue(app.extra[2])
        viewModel.undo(planner: app.planner)

        XCTAssertEqual(app.queue, before + [app.extra[2]])
    }

    func testOneUndoRestoresEveryRowRemovedWhileTheToastWasUp() async throws {
        let app = try await Harness.make(self)
        _ = techPlan(app, afterPlan: .stop)
        let viewModel = QueueViewModel()
        let before = app.queue

        viewModel.remove(app.tech[2], player: app.player, planner: app.planner)
        viewModel.remove(app.news[1], player: app.player, planner: app.planner)
        viewModel.undo(planner: app.planner)

        XCTAssertEqual(app.queue, before)
    }
}
