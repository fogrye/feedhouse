import Observation
import PodKnotCore
import SwiftUI

@MainActor @Observable
final class QueueViewModel {
    var editMode: EditMode = .inactive
    var confirmingClear = false
    var markingPlayedFailed = false

    func queueCount(for player: PlayerProxy) -> String {
        "\(player.queue.count) \(player.queue.count == 1 ? "episode" : "episodes") in Up Next"
    }

    func queueSubtitle(for episodeID: EpisodeID, libraryStore: LibraryStore) -> String? {
        guard let episode = libraryStore.episode(id: episodeID) else { return nil }
        return EpisodeRowPresentation.dateAndDuration(episode, episode.duration)
    }

    func isPlayed(_ episodeID: EpisodeID, libraryStore: LibraryStore) -> Bool {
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

    func moveQueue(from source: IndexSet, to destination: Int, player: PlayerProxy) {
        guard let index = source.first else { return }
        let target = destination > index ? destination - 1 : destination
        guard target != index else { return }
        player.moveQueue(from: index, to: target)
    }

    func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
