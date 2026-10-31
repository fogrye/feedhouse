import XCTest
@testable import FeedHouse

@MainActor
final class PlaybackDockCollapseTests: XCTestCase {
    func testScrollingDownCollapsesTheDock() {
        let viewModel = AppShellViewModel()
        viewModel.updatePlaybackDock(for: .dragBegan, hasPlayer: true)
        viewModel.updatePlaybackDock(for: .downward, hasPlayer: true)
        XCTAssertTrue(viewModel.isPlaybackDockCompact)
    }

    /// The listener taps the collapsed dock while the list is still coasting down: the coast keeps
    /// reporting downward scrolling, and the dock must stay open for them.
    func testCoastingScrollDoesNotCollapseADockTheListenerExpanded() {
        let viewModel = collapsedDock()
        viewModel.expandPlaybackDock()
        viewModel.updatePlaybackDock(for: .downward, hasPlayer: true)
        XCTAssertFalse(viewModel.isPlaybackDockCompact)
    }

    func testReselectingTheTabOfACollapsedDockHoldsItOpen() {
        let viewModel = collapsedDock()
        viewModel.selectDockTab(viewModel.selection)
        XCTAssertFalse(viewModel.isPlaybackDockCompact)
        viewModel.updatePlaybackDock(for: .downward, hasPlayer: true)
        XCTAssertFalse(viewModel.isPlaybackDockCompact)
    }

    func testANewDragRightAfterExpandingStillLeavesTheDockOpen() {
        let viewModel = collapsedDock()
        viewModel.expandPlaybackDock()
        viewModel.updatePlaybackDock(for: .dragBegan, hasPlayer: true)
        viewModel.updatePlaybackDock(for: .downward, hasPlayer: true)
        XCTAssertFalse(viewModel.isPlaybackDockCompact)
    }

    private func collapsedDock() -> AppShellViewModel {
        let viewModel = AppShellViewModel()
        viewModel.updatePlaybackDock(for: .downward, hasPlayer: true)
        XCTAssertTrue(viewModel.isPlaybackDockCompact)
        return viewModel
    }
}
