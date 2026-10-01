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

    /// Home reads the recent pool by ID (see `RecentEpisodes`) and looks up only the episodes it may show, so a
    /// change to any other episode, including progress on the one playing, doesn't redraw it.
    private func followedPoolEpisodes(
        in libraryStore: LibraryStore, where include: (EpisodeID) -> Bool
    ) -> [StoredEpisode] {
        let followedFeedIDs = Set(libraryStore.podcasts.map(\.feedID))
        return libraryStore.recentEpisodeIDs
            .filter { followedFeedIDs.contains($0.feedID) && include($0) }
            .compactMap { libraryStore.episode(id: $0) }
    }

    /// The episode in the player and those in the queue are left out: the player already offers them.
    func continueListening(in libraryStore: LibraryStore, current: EpisodeID?) -> [StoredEpisode] {
        let current = current ?? libraryStore.session.current
        let queued = libraryStore.queuedEpisodeIDs
        return followedPoolEpisodes(in: libraryStore) { $0 != current && !queued.contains($0) }
            .filter { $0.isListened && !$0.isPlayed }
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
        let counts = libraryStore.feedSummaries
        let releases = followedPoolEpisodes(in: libraryStore) { counts[$0.feedID]?.newestNew == $0 }
        return RecentEpisodeRules.newestFirst(releases).compactMap { _, episode in
            guard let count = counts[episode.id.feedID], let podcast = podcastsByFeed[episode.id.feedID] else {
                return nil
            }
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
