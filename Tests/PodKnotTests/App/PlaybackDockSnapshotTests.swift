import SwiftUI
import XCTest
@testable import PodKnot

final class PlaybackDockSnapshotTests: SnapshotTestCase {
    private static let size = CGSize(width: SnapshotTestCase.screen.width, height: 200)

    /// Without a player the tab row sits vertically centred in the dock.
    func testEmptyLibraryDockCentersTabs() async throws {
        let context = try await PreviewContext(scenario: .empty)
        try await assertViewSnapshot(dock(context, selection: .library, compact: false), size: Self.size)
    }

    /// The expanded dock stacks the mini player above the tabs. Light only: dark Liquid Glass rim lighting
    /// differs between simulator models by more than the comparison tolerates.
    func testExpandedDockWithPlayer() async throws {
        let context = try await PreviewContext(scenario: .paused)
        try await assertViewSnapshot(dock(context, selection: .home, compact: false), size: Self.size)
    }

    /// The compact dock is 56 pt tall: the selected tab on the left and the whole mini player, play control
    /// included, inside its bounds.
    func testCompactDockFitsMiniPlayer() async throws {
        let context = try await PreviewContext(scenario: .paused)
        try await assertViewSnapshot(dock(context, selection: .library, compact: true), size: Self.size)
    }

    /// A title longer than the accessory fades at its edge; the mini player keeps the short-title width and
    /// its play control stays inside the dock.
    func testLongEpisodeTitleKeepsMiniPlayerWidth() async throws {
        var titles = PreviewSamples.Titles()
        titles.currentEpisode = "First Coordinates — an intentionally long fixture title that verifies the bottom "
            + "player remains usable when episode metadata exceeds the accessory's available width"
        let context = try await PreviewContext(scenario: .paused, titles: titles)
        try await assertViewSnapshot(dock(context, selection: .home, compact: false), size: Self.size)
    }

    private func dock(_ context: PodKnot.PreviewContext, selection: PlaybackDockTab, compact: Bool) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            PlaybackDock(
                player: context.player,
                theme: .petrol,
                selection: .constant(selection),
                isCompact: compact,
                onExpand: {},
                onOpen: { _ in }
            )
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        // The marquee rests at its static fade instead of starting to scroll mid-capture.
        .environment(\._accessibilityReduceMotion, true)
        .previewEnvironment(context)
    }
}
