import Foundation
import MediaPlayer

@MainActor
final class SystemAudioBridge {
    private weak var controller: PlaybackController?
    private let artworkStore: ArtworkStore
    private let commandCenter = MPRemoteCommandCenter.shared()
    private let nowPlaying = MPNowPlayingInfoCenter.default()
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var artworkTask: Task<Void, Never>?
    private var artworkIdentity: PlaybackIdentity?
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?
    private var latestProjection: PlayerControllerProjection?

    init(controller: PlaybackController, artworkStore: ArtworkStore) {
        self.controller = controller
        self.artworkStore = artworkStore
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandCenter.skipForwardCommand.preferredIntervals = [30]
        register(commandCenter.playCommand) { $0.resumePlayback() }
        register(commandCenter.pauseCommand) { $0.pausePlayback() }
        register(commandCenter.togglePlayPauseCommand) { $0.togglePlayPause() }
        register(commandCenter.skipBackwardCommand) { $0.skipBackward() }
        register(commandCenter.skipForwardCommand) { $0.skipForward() }
        // Headsets and AirPods send next/previous track (a double or triple press), not skip; the lock screen keeps
        // showing the skip buttons.
        register(commandCenter.nextTrackCommand) { controller in
            switch PlaybackPreferences.headphoneControls() {
            case .skip: controller.skipForward()
            case .nextEpisode: controller.playNextEpisode()
            }
        }
        register(commandCenter.previousTrackCommand) { $0.skipBackward() }
        registerPositionChange()
        controller.bind(self)
    }

    isolated deinit {
        artworkTask?.cancel()
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
    }

    func accept(_ projection: PlayerControllerProjection) {
        latestProjection = projection
        guard let prepared = projection.prepared else {
            artworkTask?.cancel()
            artworkIdentity = nil
            artworkURL = nil
            artwork = nil
            nowPlaying.nowPlayingInfo = nil
            return
        }

        if artworkIdentity != prepared.identity || artworkURL != prepared.artworkURL {
            artworkTask?.cancel()
            artworkIdentity = prepared.identity
            artworkURL = prepared.artworkURL
            artwork = nil
            artworkTask = Task { @MainActor [weak self, artworkStore] in
                for await snapshot in artworkStore.updates(for: prepared.artworkURL) {
                    guard !Task.isCancelled,
                          let self,
                          self.artworkIdentity == prepared.identity,
                          self.artworkURL == prepared.artworkURL
                    else {
                        return
                    }
                    guard let image = snapshot.image else { continue }
                    self.artwork = Self.mediaArtwork(for: image)
                    if let latestProjection = self.latestProjection {
                        self.publish(latestProjection)
                    }
                }
            }
        }
        publish(projection)
    }

    nonisolated static func mediaArtwork(for image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    static func nowPlayingInfo(
        for projection: PlayerControllerProjection,
        artwork: MPMediaItemArtwork?
    ) -> [String: Any]? {
        guard let prepared = projection.prepared else { return nil }
        let elapsed = projection.clock.position.isFinite ? max(0, projection.clock.position) : 0
        let duration = projection.playback.duration.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let rate = projection.playback.state == .playing ? projection.playback.rate : 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: prepared.title,
            MPMediaItemPropertyAlbumTitle: prepared.podcastTitle,
            MPMediaItemPropertyArtist: prepared.author ?? prepared.podcastTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate
        ]
        info[MPMediaItemPropertyArtwork] = artwork
        return info
    }

    private func publish(_ projection: PlayerControllerProjection) {
        nowPlaying.nowPlayingInfo = Self.nowPlayingInfo(for: projection, artwork: artwork)
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (PlaybackController) -> Void) {
        let target = command.addTarget { [weak controller] _ in
            guard let controller else { return .noSuchContent }
            Task { @MainActor in
                action(controller)
            }
            return .success
        }
        commandTargets.append((command, target))
    }

    private func registerPositionChange() {
        let command = commandCenter.changePlaybackPositionCommand
        let target = command.addTarget { [weak controller] event in
            guard let controller, let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = event.positionTime
            Task { @MainActor in
                controller.seek(to: position)
            }
            return .success
        }
        commandTargets.append((command, target))
    }
}
