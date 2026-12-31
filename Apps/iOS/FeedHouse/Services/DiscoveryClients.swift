import Foundation
import Observation
import FeedHouseCore

/// Catalogues searched beside the directory.
@MainActor
protocol PodcastSearchSources: AnyObject {
    var searchSources: [ProxySearchSource] { get }
    /// Identifies the account the sources belong to; nil without one.
    var searchAccount: UUID? { get }
    func search(source: String, query: String) async throws -> [DirectoryPodcast]
}

extension GPodderSyncService: PodcastSearchSources {}

@MainActor
@Observable
final class DiscoveryClients {
    let directory: PodcastDirectoryClient
    let rss: RSSClient
    /// Set once the sync service exists.
    var sources: (any PodcastSearchSources)?

    init(directory: PodcastDirectoryClient, rss: RSSClient) {
        self.directory = directory
        self.rss = rss
    }
}
