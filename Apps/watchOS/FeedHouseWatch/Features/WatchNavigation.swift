import Foundation
import Observation
import FeedHouseCore

enum WatchRoute: Hashable {
    case library
    case list(WatchEpisodeList)
    case podcast(FeedID)
    case episode(EpisodeID)
    case downloads
    case speed
    case upNext
    case playbackIssue
}

/// Two layers: the browsing stack (`path`) and the player, which covers it from the bottom with its own stack
/// (`playerPath`) for what opens from the player. Playback options fade in over the player instead of pushing.
@MainActor
@Observable
final class WatchNavigation {
    var path: [WatchRoute] = []
    var isPlayerPresented = false
    var playerPath: [WatchRoute] = []
    var showsOptions = false
    var error: String?
    private(set) var isWorking = false

    /// The route on top of whichever layer is in front; nil for Home, or for the player (or its options) itself.
    var topRoute: WatchRoute? { isPlayerPresented ? playerPath.last : path.last }
    /// The player itself is in front, with nothing pushed or faded in over it.
    var isPlayerFrontmost: Bool { isPlayerPresented && playerPath.isEmpty && !showsOptions }

    /// Pushes onto the layer in front, so a route opened while the player is up shows over it.
    func push(_ route: WatchRoute) {
        if isPlayerPresented { playerPath.append(route) } else { path.append(route) }
    }

    /// Brings the bare player to the front: presents it, or pops what was pushed or faded in over it.
    func showPlayer() {
        playerPath = []
        showsOptions = false
        isPlayerPresented = true
    }

    func dismissPlayer() {
        isPlayerPresented = false
        playerPath = []
        showsOptions = false
    }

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
