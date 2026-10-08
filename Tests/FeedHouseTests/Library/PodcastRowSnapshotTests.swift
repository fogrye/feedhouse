import SwiftUI
import XCTest
@testable import FeedHouse

final class PodcastRowSnapshotTests: SnapshotTestCase {
    /// A long title fades out before the "new" badge instead of wrapping or pushing it off the row.
    func testLongTitleFadesBesideNewBadge() async throws {
        let context = try await PreviewContext(scenario: .populated)
        let rows = VStack(spacing: 0) {
            PodcastRow(
                title: "Field Atlas: Stories of Nature, Science, and the Places We Call Home",
                subtitle: "FeedHouse", artworkURL: nil, newEpisodeCount: 2
            )
            Divider().padding(.leading, 68)
            PodcastRow(title: "Field Notes", subtitle: "Mara Chen", artworkURL: nil, newEpisodeCount: 0)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .previewEnvironment(context)

        try await assertViewSnapshot(rows, size: CGSize(width: Self.screen.width, height: 170))
        try await assertViewSnapshot(rows, size: CGSize(width: Self.screen.width, height: 170), style: .dark)
    }
}
