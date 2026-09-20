import Foundation
import MediaPlayer

@MainActor
final class SystemAudioBridge {
    private weak var controller: PlaybackController?
    private let commandCenter = MPRemoteCommandCenter.shared()
    private let nowPlaying = MPNowPlayingInfoCenter.default()
    private var commandTargets: [(MPRemoteCommand, Any)] = []

    init(controller: PlaybackController) {
        self.controller = controller
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandCenter.skipForwardCommand.preferredIntervals = [30]
        register(commandCenter.playCommand) { $0.resumePlayback() }
        register(commandCenter.pauseCommand) { $0.pausePlayback() }
        register(commandCenter.togglePlayPauseCommand) { $0.togglePlayPause() }
        register(commandCenter.skipBackwardCommand) { $0.skipBackward() }
        register(commandCenter.skipForwardCommand) { $0.skipForward() }
        registerPositionChange()
        controller.bind(self)
    }

    isolated deinit {
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
    }

    func accept(_ projection: PlayerControllerProjection) {
        guard let prepared = projection.prepared else {
            nowPlaying.nowPlayingInfo = nil
            return
        }

        let elapsed = projection.clock.position.isFinite ? max(0, projection.clock.position) : 0
        let duration = projection.playback.duration.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let rate = projection.playback.state == .playing ? projection.playback.rate : 0
        nowPlaying.nowPlayingInfo = [
            MPMediaItemPropertyTitle: prepared.title,
            MPMediaItemPropertyAlbumTitle: prepared.podcastTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
        ]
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
