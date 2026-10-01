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

    /// Home reads only the recent pool, which holds every episode it can show (see `RecentEpisodes`).
    private func followedEpisodes(in libraryStore: LibraryStore) -> [StoredEpisode] {
        let followedFeedIDs = Set(libraryStore.podcasts.map(\.feedID))
        return libraryStore.recentEpisodes.filter { followedFeedIDs.contains($0.id.feedID) }
    }

    /// The episode in the player is left out: the mini player already offers it.
    func continueListening(in libraryStore: LibraryStore, current: EpisodeID?) -> [StoredEpisode] {
        let current = current ?? libraryStore.session.current
        return followedEpisodes(in: libraryStore)
            .filter { $0.isListened && !$0.isPlayed && $0.id != current }
            .sorted {
                ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .prefix(3)
            .map { $0 }
    }

    /// Each feed's newest new episode, newest first, with how many arrived since its newest listened one.
    func newReleases(in libraryStore: LibraryStore) -> [Release] {
        let podcastsByFeed = Dictionary(
            uniqueKeysWithValues: libraryStore.podcasts.map { ($0.feedID, $0) }
        )
        let counts = libraryStore.episodeCounts
        return RecentEpisodeRules.newestFirst(followedEpisodes(in: libraryStore)).compactMap { _, episode in
            guard let count = counts[episode.id.feedID], count.newestNew == episode.id,
                  let podcast = podcastsByFeed[episode.id.feedID] else { return nil }
            return Release(podcast: podcast, episode: episode, count: count.new)
        }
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
