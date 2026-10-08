import Observation
import FeedHouseCore
import Foundation

@MainActor
@Observable
final class StudioPodcastPreviewViewModel {
    struct FeedRoute: Hashable, Identifiable {
        let id: FeedID
    }

    var outcome: FeedPreviewOutcome?
    var destination: FeedRoute?
    private let client: RSSClient

    init(client: RSSClient) {
        self.client = client
    }

    func followed(_ feedID: FeedID) {
        destination = FeedRoute(id: feedID)
    }

    func retry(feedURL: URL, library: LibraryStore) {
        outcome = nil
        Task { await load(feedURL: feedURL, library: library) }
    }

    func load(feedURL: URL, library: LibraryStore) async {
        do {
            let result = try await client.preview(url: feedURL)
            guard !Task.isCancelled else { return }
            if case .success(let podcast) = result,
               let followed = library.podcast(url: podcast.requestedURL)
                    ?? library.podcast(url: podcast.effectiveURL) {
                destination = FeedRoute(id: followed.feedID)
            } else {
                outcome = result
            }
        } catch is CancellationError {
            return
        } catch {
            outcome = .failure(.transport(.unknown))
        }
    }
}
