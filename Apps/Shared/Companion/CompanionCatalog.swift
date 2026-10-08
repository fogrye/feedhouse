import Foundation
import FeedHouseCore

/// The iPhone's recent window of its library, sent to the watch under the iPhone's feed IDs, so an episode
/// has the same ID on both devices and listening updates apply on either side.
struct CompanionCatalog: Codable, Equatable, Sendable {
    struct Feed: Codable, Equatable, Sendable {
        let feedID: FeedID
        /// The podcast with only the episodes in the window.
        let podcast: Podcast
        /// Listening state of the window's episodes, by episode guid.
        let listening: [String: ListeningState]
    }

    let feeds: [Feed]
    /// A complete catalog replaces the watch's follows; a page from "Load more" only adds episodes.
    let complete: Bool

    /// What the watch stores, without listening state, so a playback checkpoint doesn't resend the catalog.
    var contentKey: [Podcast] { feeds.map(\.podcast) }

    var episodeIDs: Set<EpisodeID> {
        Set(feeds.flatMap { feed in feed.podcast.episodes.map { EpisodeID(feedID: feed.feedID, guid: $0.guid) } })
    }
}
