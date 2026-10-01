import Foundation
import Observation
import PodKnotCore

@MainActor @Observable
final class LibraryViewModel {
    var searchText = ""
    var unfollowFailed = false
    var pendingUnfollows: Set<FeedID> = []

    func podcasts(in libraryStore: LibraryStore) -> [StoredPodcast] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return libraryStore.libraryList.podcasts }
        return libraryStore.libraryList.podcasts.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || ($0.author?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    func studioName(
        for podcast: StoredPodcast, directory: StudioDirectory, libraryStore: LibraryStore
    ) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return directory.podcasts(for: author, library: libraryStore.snapshot.podcasts).count > 1
            ? author : nil
    }

    func unfollow(_ podcast: StoredPodcast, libraryStore: LibraryStore) {
        guard pendingUnfollows.insert(podcast.feedID).inserted else { return }
        Task { @MainActor in
            defer { pendingUnfollows.remove(podcast.feedID) }
            do {
                try await libraryStore.unfollow(feedID: podcast.feedID)
            } catch {
                unfollowFailed = true
            }
        }
    }
}
