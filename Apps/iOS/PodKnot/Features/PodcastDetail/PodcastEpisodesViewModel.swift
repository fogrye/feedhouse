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
    /// Episodes whose show notes match `searchText`, searched in the database since the library in memory
    /// leaves notes out.
    private var notesMatches: (query: String, ids: Set<EpisodeID>)?
    var sortOrder = SortOrder.newest
    var hidesPlayed = false

    func episodes(for feedID: FeedID, library: LibraryStore) -> [StoredEpisode] {
        // swiftlint:disable:next view_all_episodes - All Episodes lists the whole feed
        library.allEpisodes.filter { $0.id.feedID == feedID }
    }

    /// Searches the feed's show notes for the current text, after a pause in typing.
    func searchNotes(in feedID: FeedID, library: LibraryStore) async {
        let query = searchText
        guard !query.isEmpty else {
            notesMatches = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let ids = await library.episodeIDs(in: feedID, notesContaining: query)
        guard !Task.isCancelled, query == searchText else { return }
        notesMatches = (query, ids)
    }

    func displayedEpisodes(_ episodes: [StoredEpisode]) -> [StoredEpisode] {
        let matching = episodes.filter { episode in
            searchText.isEmpty || episode.title.localizedCaseInsensitiveContains(searchText)
                || (notesMatches?.query == searchText && notesMatches?.ids.contains(episode.id) == true)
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
        // Never read the ticking clock here: the context menu tracks this read, and rebuilding an open
        // menu every tick drops the item under the finger (no highlight, missed slide-to-select).
        if isCurrent(episode, player: player),
           player.playback.state == .playing || player.playback.state == .buffering {
            return "Pause"
        }
        // Pausing persists the position, so saved progress covers the current episode too.
        return episode.progress > 0 ? "Resume" : "Play"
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
