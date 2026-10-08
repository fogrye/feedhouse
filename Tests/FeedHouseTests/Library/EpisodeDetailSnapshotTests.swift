import SwiftUI
import XCTest
@testable import FeedHouse

final class EpisodeDetailSnapshotTests: SnapshotTestCase {
    /// A long episode title wraps across the full header width, above the play button.
    func testLongTitleUsesFullWidthHeader() async throws {
        var titles = PreviewSamples.Titles()
        titles.currentEpisode = "First Coordinates — an intentionally long fixture title that verifies the bottom "
            + "player remains usable when episode metadata exceeds the accessory's available width"
        let context = try await PreviewContext(scenario: .paused, titles: titles)
        let screen = NavigationStack { EpisodeDetailView(episodeID: context.episode.id) }
            .previewEnvironment(context)
        try await assertViewSnapshot(screen, size: Self.screen)
        try await assertViewSnapshot(screen, size: Self.screen, style: .dark)
    }
}
