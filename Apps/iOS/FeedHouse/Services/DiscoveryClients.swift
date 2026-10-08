import Observation
import FeedHouseCore

@MainActor
@Observable
final class DiscoveryClients {
    let directory: PodcastDirectoryClient
    let rss: RSSClient

    init(directory: PodcastDirectoryClient, rss: RSSClient) {
        self.directory = directory
        self.rss = rss
    }
}
