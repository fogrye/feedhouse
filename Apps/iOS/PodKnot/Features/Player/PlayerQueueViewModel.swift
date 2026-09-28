import Observation
import PodKnotCore

@MainActor @Observable
final class PlayerQueueViewModel {
    var confirmingClear = false
    var markingPlayedFailed = false

    func subtitle(for episodeID: EpisodeID, in libraryStore: LibraryStore) -> String? {
        guard let episode = libraryStore.episode(id: episodeID) else { return nil }
        return EpisodeRowPresentation.dateAndDuration(episode, episode.duration)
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

    func clearQueue(on player: PlayerProxy) {
        player.clearQueue()
    }

    func playQueued(_ episodeID: EpisodeID, on player: PlayerProxy) {
        player.playQueued(episodeID)
    }

    func removeQueue(_ episodeID: EpisodeID, on player: PlayerProxy) {
        player.removeQueue(episodeID)
    }

    func moveQueue(from source: Int, to destination: Int, on player: PlayerProxy) {
        player.moveQueue(from: source, to: destination)
    }

    func moveQueueItem(_ identifier: String?, to index: Int, on player: PlayerProxy) -> Bool {
        guard let identifier,
              let source = player.queue.firstIndex(where: {
                  queueIdentifier(for: $0.episodeID) == identifier
              }),
              source != index
        else {
            return false
        }
        player.moveQueue(from: source, to: index)
        return true
    }

    func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
