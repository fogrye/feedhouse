import Observation
import PodKnotCore

/// A list panel that replaces the artwork and title of the expanded player.
enum PlayerPanel: Equatable {
    case queue
    case chapters
}

@MainActor @Observable
final class NowPlayingViewModel {
    var panel: PlayerPanel?
    var markingPlayedFailed = false

    func toggleQueue() {
        panel = panel == .queue ? nil : .queue
    }

    func showChapters(ifCurrent identity: PlaybackIdentity, on player: PlayerProxy) {
        guard player.playback.identity == identity else { return }
        panel = .chapters
    }

    func closePanel() {
        panel = nil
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
