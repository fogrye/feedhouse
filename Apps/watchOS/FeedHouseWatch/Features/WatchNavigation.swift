import Foundation
import Observation
import FeedHouseCore

enum WatchRoute: Hashable {
    case library
    case podcast(FeedID)
    case episode(EpisodeID)
    case downloads
    case player
    case options
    case speed
    case upNext
    case playbackIssue
}

@MainActor
@Observable
final class WatchNavigation {
    var path: [WatchRoute] = []
    var error: String?
    private(set) var isWorking = false

    func perform(_ action: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await action()
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    func unfollow(_ feedID: FeedID, runtime: WatchRuntime) async {
        await perform {
            if runtime.player.episodeID?.feedID == feedID {
                await runtime.player.pause()
            }
            let episodes = runtime.library.snapshot.episodes.filter { $0.id.feedID == feedID }
            for episode in episodes {
                runtime.downloads.cancel(episode.id)
                if episode.download != nil {
                    await runtime.downloads.remove(episode.id)
                    guard runtime.library.snapshot.downloads[episode.id] == nil else {
                        throw WatchLibraryError.downloadRemoval
                    }
                }
            }
            try await runtime.library.unfollow(feedID: feedID)
            if path.last == .podcast(feedID) { path.removeLast() }
        }
    }

    func setPlayed(_ episode: StoredEpisode, runtime: WatchRuntime) async {
        await perform {
            if runtime.player.episodeID == episode.id {
                await runtime.player.pause()
            }
            try await runtime.library.setPlayed(episode.id, isPlayed: !episode.isPlayed)
        }
    }

    func removeDownload(_ id: EpisodeID, runtime: WatchRuntime) async {
        await perform {
            if runtime.player.episodeID == id { await runtime.player.pause() }
            await runtime.downloads.remove(id)
            guard runtime.library.snapshot.downloads[id] == nil else {
                throw WatchLibraryError.downloadRemoval
            }
        }
    }
}

private enum WatchLibraryError: LocalizedError {
    case downloadRemoval
    var errorDescription: String? {
        "The download could not be removed. Your episode is still saved; try again."
    }
}
