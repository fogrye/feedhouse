import Observation
import PodKnotCore
import Foundation

@MainActor
@Observable
final class PodcastEpisodesViewModel {
    enum SortOrder {
        case newest, oldest
        var title: String {
            switch self {
            case .newest: "Newest first"
            case .oldest: "Oldest first"
            }
        }
    }

    var searchText = ""
    var sortOrder = SortOrder.newest
    var hidesPlayed = false

    func episodes(for feedID: FeedID, library: LibraryStore) -> [StoredEpisode] {
        library.snapshot.episodes.filter { $0.id.feedID == feedID }
    }

    func displayedEpisodes(_ episodes: [StoredEpisode]) -> [StoredEpisode] {
        let matching = episodes.filter { episode in
            searchText.isEmpty || episode.title.localizedCaseInsensitiveContains(searchText)
                || (episode.description?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
        let unplayed = hidesPlayed ? matching.filter { !$0.isPlayed } : matching
        return Array(unplayed.enumerated()).sorted { lhs, rhs in
            let lhsDate = lhs.element.publicationDate ?? .distantPast
            let rhsDate = rhs.element.publicationDate ?? .distantPast
            guard lhsDate != rhsDate else {
                return sortOrder == .newest ? lhs.offset < rhs.offset : lhs.offset > rhs.offset
            }
            return sortOrder == .newest ? lhsDate > rhsDate : lhsDate < rhsDate
        }.map(\.element)
    }
}

@MainActor
@Observable
final class PodcastEpisodeRowsViewModel {
    var playedMutationFailed = false

    func isCurrent(_ episode: StoredEpisode, player: PlayerProxy) -> Bool {
        player.playback.identity?.episodeID == episode.id
    }

    func primaryAction(for episode: StoredEpisode, player: PlayerProxy) {
        if episode.isPlayed || !isCurrent(episode, player: player) {
            player.playEpisode(episode.id)
            return
        }
        switch player.playback.state {
        case .playing, .buffering: player.togglePlayPause()
        case .paused: player.resumePlayback()
        case .idle, .loading, .failed: player.playEpisode(episode.id)
        }
    }

    func primaryLabel(for episode: StoredEpisode, state: EpisodeRowState, player: PlayerProxy) -> String {
        switch state {
        case .queued: "Play Now"
        case .playing: "Pause"
        case .played: "Replay"
        default: playLabel(for: episode, player: player)
        }
    }

    func playLabel(for episode: StoredEpisode, player: PlayerProxy) -> String {
        if episode.isPlayed { return "Play Again" }
        // Check the non-ticking playback identity first so rows for other episodes never read the clock.
        if episode.progress > 0
            || (player.playback.identity?.episodeID == episode.id
                && player.clock.identity?.episodeID == episode.id && player.clock.position > 0) {
            return "Resume"
        }
        return "Play"
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool, actions: EpisodeActions) {
        Task {
            do {
                try await actions.setPlayed(episodeID, isPlayed: isPlayed)
            } catch {
                playedMutationFailed = true
            }
        }
    }
}
