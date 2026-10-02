import Foundation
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

    /// Converts List's `onMove` destination, an insertion point before removal, to the index the row ends at.
    func moveQueue(from source: IndexSet, to destination: Int, on player: PlayerProxy) {
        guard let index = source.first else { return }
        let target = destination > index ? destination - 1 : destination
        guard target != index else { return }
        player.moveQueue(from: index, to: target)
    }

    func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
