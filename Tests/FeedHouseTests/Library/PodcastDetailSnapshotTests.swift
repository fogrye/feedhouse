import SwiftUI
import XCTest
@testable import FeedHouse

final class PodcastDetailSnapshotTests: SnapshotTestCase {
    /// The identity header: "Following" sits to the right of, and level with, the episode count; categories
    /// sit below them; latest episodes follow.
    func testHeaderPlacesFollowingBesideEpisodeSummary() async throws {
        let context = try await PreviewContext(scenario: .paused)
        let screen = NavigationStack { PodcastDetailView(feedID: context.podcast.feedID) }
            .previewEnvironment(context)
        try await assertViewSnapshot(screen, size: Self.screen)
        try await assertViewSnapshot(screen, size: Self.screen, style: .dark)
    }

    /// A long podcast title wraps across the full header width above "Latest episodes".
    func testLongTitleUsesFullWidthIdentityHeader() async throws {
        var titles = PreviewSamples.Titles()
        titles.podcast = "Field Atlas: Stories of Nature, Science, and the Places We Call Home"
        let context = try await PreviewContext(scenario: .paused, titles: titles)
        let screen = NavigationStack { PodcastDetailView(feedID: context.podcast.feedID) }
            .previewEnvironment(context)
        try await assertViewSnapshot(screen, size: Self.screen)
    }
}
