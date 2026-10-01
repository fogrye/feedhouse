import Observation
import PodKnotCore

@MainActor @Observable
final class HomeViewModel {
    struct Release: Identifiable {
        let podcast: StoredPodcast
        let episode: StoredEpisode
        var count: Int
        var id: EpisodeID { episode.id }
    }

    var markingPlayedFailed = false

    private func followedEpisodes(in libraryStore: LibraryStore) -> [StoredEpisode] {
        let followedFeedIDs = Set(libraryStore.snapshot.podcasts.map(\.feedID))
        return libraryStore.snapshot.episodes.filter { followedFeedIDs.contains($0.id.feedID) }
    }

    /// The episode in the player is left out: the mini player already offers it.
    func continueListening(in libraryStore: LibraryStore, current: EpisodeID?) -> [StoredEpisode] {
        let current = current ?? libraryStore.snapshot.current
        return followedEpisodes(in: libraryStore)
            .filter { $0.isListened && !$0.isPlayed && $0.id != current }
            .sorted {
                ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .prefix(3)
            .map { $0 }
    }

    func newReleases(in libraryStore: LibraryStore) -> [Release] {
        let podcastsByFeed = Dictionary(
            uniqueKeysWithValues: libraryStore.snapshot.podcasts.map { ($0.feedID, $0) }
        )
        var indicesByFeed = [FeedID: Int]()
        var releases = [Release]()
        for episode in RecentEpisodeRules.newEpisodes(
            followedEpisodes(in: libraryStore), excluding: libraryStore.snapshot.scheduledEpisodeIDs
        ) {
            if let index = indicesByFeed[episode.id.feedID] {
                releases[index].count += 1
            } else if let podcast = podcastsByFeed[episode.id.feedID] {
                indicesByFeed[episode.id.feedID] = releases.count
                releases.append(Release(podcast: podcast, episode: episode, count: 1))
            }
        }
        return releases
    }

    /// A single new episode opens directly; several open the podcast at its latest episodes.
    func route(for release: Release) -> any Hashable {
        release.count == 1
            ? AppShellViewModel.EpisodeRoute(episodeID: release.episode.id)
            : AppShellViewModel.PodcastRoute(feedID: release.podcast.feedID, scrollToLatestEpisodes: true)
    }

    func play(_ episodeID: EpisodeID, player: PlayerProxy) {
        if player.playback.identity?.episodeID == episodeID {
            switch player.playback.state {
            case .playing, .buffering: player.togglePlayPause()
            case .paused: player.resumePlayback()
            default: player.playEpisode(episodeID)
            }
        } else {
            player.playEpisode(episodeID)
        }
    }

    func markPlayed(_ episodeID: EpisodeID, actions: EpisodeActions) {
        Task {
            do {
                try await actions.setPlayed(episodeID, isPlayed: true)
            } catch {
                markingPlayedFailed = true
            }
        }
    }
}
