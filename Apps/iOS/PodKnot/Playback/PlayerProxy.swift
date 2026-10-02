import Foundation
import Observation
import PodKnotCore

@MainActor
@Observable
final class PlayerProxy {
    private let controller: PlaybackController
    private let artworkStore: ArtworkStore
    private var preparedInput: PlayerPreparedInput?
    private var presentationGeneration: UInt64 = 0
    private var prewarmTask: Task<Void, Never>?
    private var preparedRevision: UInt64 = 0

    private(set) var prepared: PreparedSnapshot?
    private(set) var playback = PlaybackProjection.idle
    private(set) var clock = ClockProjection.empty
    private(set) var queue: [QueueRowProjection] = []
    private(set) var sleepTimer = SleepTimerProjection.inactive
    private(set) var actionError: PlayerActionError?

    init(controller: PlaybackController, artworkStore: ArtworkStore) {
        self.controller = controller
        self.artworkStore = artworkStore
        controller.bind(self)
    }

    func playEpisode(_ episodeID: EpisodeID, startingAt: TimeInterval? = nil) {
        controller.playEpisode(episodeID, startingAt: startingAt)
    }

    func togglePlayPause() {
        controller.togglePlayPause()
    }

    func resumePlayback() {
        controller.resumePlayback()
    }

    func retryPlayback() {
        controller.retryPlayback()
    }

    func skipBackward() {
        controller.skipBackward()
    }

    func skipForward() {
        controller.skipForward()
    }

    func seek(to position: TimeInterval) {
        controller.seek(to: position)
    }

    func setRate(_ rate: Double) {
        controller.setRate(rate)
    }

    func setSleepDuration(_ duration: TimeInterval) {
        controller.setSleepDuration(duration)
    }

    func setSleepEndOfChapter() {
        controller.setSleepEndOfChapter()
    }

    func setSleepEndOfEpisode() {
        controller.setSleepEndOfEpisode()
    }

    func cancelSleepTimer() {
        controller.cancelSleepTimer()
    }

    func playNext(_ episodeID: EpisodeID) {
        controller.playNext(episodeID)
    }

    func addToQueue(_ episodeID: EpisodeID) {
        controller.addToQueue(episodeID)
    }

    func addToQueue(_ episodeIDs: [EpisodeID]) {
        controller.addToQueue(episodeIDs)
    }

    func playQueued(_ episodeID: EpisodeID) {
        controller.playQueued(episodeID)
    }

    func removeQueue(_ episodeID: EpisodeID) {
        controller.removeQueue(episodeID)
    }

    /// Indices are positions in `queue`, which skips episodes the library can't resolve, so the move goes
    /// to the controller by episode rather than by index.
    func moveQueue(from source: Int, to destination: Int) {
        guard queue.indices.contains(source), queue.indices.contains(destination), source != destination else { return }
        controller.moveQueue(queue[source].episodeID, toPositionOf: queue[destination].episodeID)
    }

    func clearQueue() {
        controller.clearQueue()
    }

    func accept(_ projection: PlayerControllerProjection) {
        if projection.prepared != preparedInput {
            preparedInput = projection.prepared
            prewarmTask?.cancel()
            presentationGeneration &+= 1
            if let input = projection.prepared {
                preparedRevision &+= 1
                prepared = PreparedSnapshot(
                    identity: input.identity,
                    title: input.title,
                    podcastTitle: input.podcastTitle,
                    author: input.author,
                    publicationDate: input.publicationDate,
                    duration: input.duration,
                    artworkURL: input.artworkURL,
                    chapters: input.chapters,
                    artwork: ArtworkSnapshot.fallback.image,
                    palette: ArtworkSnapshot.fallback.palette,
                    revision: preparedRevision
                )
                prewarm(input, generation: presentationGeneration)
            } else {
                prepared = nil
                prewarmTask = nil
            }
        }
        if playback != projection.playback {
            playback = projection.playback
        }
        if clock != projection.clock {
            clock = projection.clock
        }
        if queue != projection.queue {
            queue = projection.queue
        }
        if sleepTimer != projection.sleepTimer {
            sleepTimer = projection.sleepTimer
        }
        if actionError != projection.actionError {
            actionError = projection.actionError
        }
    }

    func acceptClock(_ clock: ClockProjection) {
        if self.clock != clock {
            self.clock = clock
        }
    }

    private func prewarm(_ input: PlayerPreparedInput, generation: UInt64) {
        prewarmTask = Task { @MainActor [weak self, artworkStore] in
            for await artwork in artworkStore.updates(for: input.artworkURL) {
                guard !Task.isCancelled,
                      let self,
                      self.presentationGeneration == generation,
                      self.preparedInput == input
                else {
                    return
                }
                guard !artwork.isFallback else { continue }
                self.preparedRevision &+= 1
                self.prepared = PreparedSnapshot(
                    identity: input.identity,
                    title: input.title,
                    podcastTitle: input.podcastTitle,
                    author: input.author,
                    publicationDate: input.publicationDate,
                    duration: input.duration,
                    artworkURL: input.artworkURL,
                    chapters: input.chapters,
                    artwork: artwork.image,
                    palette: artwork.palette,
                    revision: self.preparedRevision
                )
            }
        }
    }
}
