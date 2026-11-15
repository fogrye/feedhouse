import Observation
import FeedHouseCore

@MainActor
@Observable
final class EpisodeActions {
    private let library: LibraryStore
    private let player: PlayerProxy
    private(set) var pendingPlayedMutations: Set<EpisodeID> = []

    init(library: LibraryStore, player: PlayerProxy) {
        self.library = library
        self.player = player
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) async throws {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        defer { pendingPlayedMutations.remove(episodeID) }
        try await library.setPlayed(episodeID, isPlayed: isPlayed)
        if isPlayed { player.withdrawFromQueue([episodeID]) }
    }

    /// Fire-and-forget for screens; each keeps its own failure flag and alert.
    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool, onFailure: @escaping @MainActor () -> Void) {
        Task {
            do {
                try await setPlayed(episodeID, isPlayed: isPlayed)
            } catch {
                onFailure()
            }
        }
    }
}
