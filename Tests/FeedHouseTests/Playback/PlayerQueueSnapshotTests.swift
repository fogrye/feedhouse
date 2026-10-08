import SwiftUI
import XCTest
@testable import FeedHouse

final class PlayerQueueSnapshotTests: SnapshotTestCase {
    /// The empty message is centred in the space the expanded queue panel gets between its header and the
    /// player's seek bar.
    func testEmptyExpandedQueueCentersMessage() async throws {
        let context = try await PreviewContext(scenario: .paused)
        context.player.clearQueue()
        await waitUntil { context.player.queue.isEmpty }

        let panel = PlayerQueueView(player: context.player, onOpenEpisode: { _, _ in }, onOpenPodcast: { _ in })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .previewEnvironment(context)
        try await assertViewSnapshot(panel, size: CGSize(width: Self.screen.width, height: 460))
        try await assertViewSnapshot(panel, size: CGSize(width: Self.screen.width, height: 460), style: .dark)
    }
}
