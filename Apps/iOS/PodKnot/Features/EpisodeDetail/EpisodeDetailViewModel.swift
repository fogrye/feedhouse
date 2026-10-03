import Foundation
import Observation
import PodKnotCore

@MainActor
@Observable
final class EpisodeDetailViewModel {
    var markingPlayedFailed = false

    func hasStudio(_ author: String, directory: StudioDirectory, library: LibraryStore) -> Bool {
        directory.podcasts(for: author, library: library.podcasts).count > 1
    }

    func isCurrent(_ episode: StoredEpisode, player: PlayerProxy) -> Bool {
        player.playback.identity?.episodeID == episode.id
    }
    /// Loading counts as playing, as in the mini player: the listener asked for it to play, so the card offers Pause.
    func isPlaying(_ episode: StoredEpisode, player: PlayerProxy) -> Bool {
        isCurrent(episode, player: player) && [.loading, .playing, .buffering].contains(player.playback.state)
    }
    func hasProgress(_ episode: StoredEpisode, player: PlayerProxy) -> Bool {
        episode.progress > 0 || (isCurrent(episode, player: player) && player.clock.identity?.episodeID == episode.id
            && player.clock.position > 0)
    }
    func primaryButtonTitle(for episode: StoredEpisode, player: PlayerProxy) -> String {
        if isPlaying(episode, player: player) { return "Pause" }
        if episode.isPlayed { return "Play again" }
        if hasProgress(episode, player: player) { return "Resume" }
        return "Play"
    }
    func primaryTime(for episode: StoredEpisode, player: PlayerProxy) -> String {
        let displayedDuration = isCurrent(episode, player: player) ? (player.playback.duration ?? episode.duration) : episode.duration
        guard let duration = displayedDuration, duration.isFinite, duration > 0 else { return "—" }
        if !isPlaying(episode, player: player) && (episode.isPlayed || !hasProgress(episode, player: player)) {
            return "\(Int(ceil(duration / 60))) min"
        }
        let position = isCurrent(episode, player: player) && player.clock.identity?.episodeID == episode.id
            ? player.clock.position : episode.progress
        return EpisodeRowPresentation.minutesLeft(duration - (position.isFinite ? position : 0))
    }
    func primaryLabel(for episode: StoredEpisode, player: PlayerProxy) -> String {
        if isPlaying(episode, player: player) { return "Pause Episode" }
        if episode.isPlayed { return "Play Again" }
        if hasProgress(episode, player: player) { return "Resume Episode" }
        return "Play Episode"
    }
    func primaryAction(for episode: StoredEpisode, player: PlayerProxy) {
        if isPlaying(episode, player: player) {
            player.togglePlayPause()
        } else if episode.isPlayed {
            player.playEpisode(episode.id)
        } else {
            player.playOrToggle(episode.id)
        }
    }
    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool, actions: EpisodeActions) {
        actions.setPlayed(episodeID, isPlayed: isPlayed) { self.markingPlayedFailed = true }
    }
    func play(_ episode: StoredEpisode, from chapter: Chapter, player: PlayerProxy) {
        if player.prepared?.identity.episodeID == episode.id {
            player.seek(to: chapter.startTime)
        } else {
            player.playEpisode(episode.id, startingAt: chapter.startTime)
        }
    }
    func activeChapterIndex(for episode: StoredEpisode, player: PlayerProxy) -> Int? {
        guard player.prepared?.identity.episodeID == episode.id,
              player.clock.identity?.episodeID == episode.id else { return nil }
        return episode.chapters.lastIndex { $0.startTime <= player.clock.position }
    }
    func metadata(for episode: StoredEpisode) -> [String] {
        [episode.publicationDate?.formatted(date: .abbreviated, time: .omitted),
         episode.duration.map(PlaybackProgressFormat.time)].compactMap { $0 }
    }
}
