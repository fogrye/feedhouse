import XCTest
@testable import FeedHouse
import FeedHouseCore

extension FollowOutcome {
    /// The feed's id, whether this follow added it or it was already followed.
    var feedID: FeedID {
        switch self {
        case .followed(let id), .alreadyFollowing(let id): id
        }
    }

    /// The id of a feed this follow added; nil when it was already followed. Unwrap it with `XCTUnwrap`.
    var newFeedID: FeedID? {
        if case .followed(let id) = self { id } else { nil }
    }
}

extension LibraryStore {
    /// Follows `podcast` and returns its feed id, failing the test when it was already followed.
    @MainActor
    func followNew(_ podcast: Podcast, file: StaticString = #filePath, line: UInt = #line) async throws -> FeedID {
        let outcome = try await follow(podcast)
        return try XCTUnwrap(outcome.newFeedID, "\(podcast.title) was already followed", file: file, line: line)
    }
}
