import Observation
import PodKnotCore

@MainActor @Observable
final class NowPlayingViewModel {
    var presentingQueue = false
    var presentingChapters = false
    var markingPlayedFailed = false

    func toggleQueue() {
        presentingChapters = false
        presentingQueue.toggle()
    }

    func showChapters(ifCurrent identity: PlaybackIdentity, on player: PlayerProxy) {
        guard player.playback.identity == identity else { return }
        presentingChapters = true
    }

    func isPlayed(_ episodeID: EpisodeID, in libraryStore: LibraryStore) -> Bool {
        libraryStore.episode(id: episodeID)?.isPlayed ?? false
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool, actions: EpisodeActions) {
        Task {
            do {
                try await actions.setPlayed(episodeID, isPlayed: isPlayed)
            } catch {
                markingPlayedFailed = true
            }
        }
    }

    func transportLabel(for player: PlayerProxy) -> String {
        switch player.playback.state {
        case .idle:
            "Idle"
        case .loading:
            "Loading"
        case .playing:
            "Playing"
        case .paused:
            "Paused"
        case .buffering:
            "Buffering"
        case .failed:
            "Unable to play this episode"
        }
    }
}
