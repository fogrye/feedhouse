import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

extension LibraryStore {
    /// Follows "Test Podcast" (https://example.com/feed.xml) with episodes "a", "b" and "c" titled "A", "B" and "C",
    /// each 100 seconds long unless `firstDuration` says otherwise for "a".
    @MainActor
    func followTestPodcast(
        firstDuration: TimeInterval? = 100, firstChapters: [Chapter] = []
    ) async throws -> (a: EpisodeID, b: EpisodeID, c: EpisodeID) {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let podcast = Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Test Podcast",
            episodes: ["a", "b", "c"].map { guid in
                Episode(guid: guid, title: guid.uppercased(),
                        enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                        duration: guid == "a" ? firstDuration : 100,
                        chapters: guid == "a" ? firstChapters : [])
            }
        )
        let feedID = try await followNew(podcast)
        return (EpisodeID(feedID: feedID, guid: "a"), EpisodeID(feedID: feedID, guid: "b"),
                EpisodeID(feedID: feedID, guid: "c"))
    }
}
