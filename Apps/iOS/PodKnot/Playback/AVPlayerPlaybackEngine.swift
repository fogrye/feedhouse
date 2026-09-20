import AVFoundation
import Foundation

@MainActor
final class AVPlayerPlaybackEngine: PlaybackEngine {
    var eventHandler: (@MainActor (PlaybackEngineEvent) -> Void)?

    private let player = AVPlayer()
    private var identity: PlaybackIdentity?
    private var pendingAutoplay = false
    private var pendingRate = 1.0
    private var didEmitPrepared = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var likelyToKeepUpObservation: NSKeyValueObservation?

    init() {
        configureAudioSession()
        installTimeObserver()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else {
                return
            }
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = optionsValue & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0
            Task { @MainActor [weak self] in
                guard let self,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                else {
                    return
                }
                switch type {
                case .began:
                    self.eventHandler?(.interruptionBegan)
                case .ended:
                    self.eventHandler?(.interruptionEnded(shouldResume: shouldResume))
                @unknown default:
                    break
                }
            }
        }
    }

    isolated deinit {
        resetItemObservers()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
    }

    func replaceCurrentItem(
        with item: PlaybackEngineItem,
        identity: PlaybackIdentity,
        position: TimeInterval,
        rate: Double,
        shouldPlay: Bool
    ) {
        resetItemObservers()
        player.pause()
        self.identity = identity
        pendingAutoplay = shouldPlay
        pendingRate = rate
        didEmitPrepared = false

        let playerItem = AVPlayerItem(url: item.mediaURL)
        installItemObservers(for: playerItem, identity: identity)
        player.replaceCurrentItem(with: playerItem)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
    }

    func play(rate: Double) {
        pendingAutoplay = true
        pendingRate = rate
        guard player.currentItem?.status == .readyToPlay, let identity else { return }
        player.playImmediately(atRate: Float(rate))
        eventHandler?(.transport(identity, isPlaying: true))
    }

    func pause() {
        pendingAutoplay = false
        player.pause()
        if let identity {
            eventHandler?(.transport(identity, isPlaying: false))
        }
    }

    func setRate(_ rate: Double) {
        pendingRate = rate
        if player.rate != 0 {
            player.rate = Float(rate)
        }
    }

    func seek(to position: TimeInterval, identity: PlaybackIdentity, seekGeneration: UInt64) {
        guard self.identity == identity else { return }
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                self.eventHandler?(.seekCompleted(identity, seekGeneration: seekGeneration, position: position, succeeded: finished))
            }
        }
    }

    func stop() {
        pendingAutoplay = false
        resetItemObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        identity = nil
    }

    func currentPosition() -> TimeInterval? {
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : nil
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // The engine still projects AVPlayer errors when the system rejects activation.
        }
    }

    private func installTimeObserver() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let position = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                guard let self, let identity = self.identity else { return }
                self.eventHandler?(.time(identity, position))
            }
        }
    }

    private func installItemObservers(for item: AVPlayerItem, identity: PlaybackIdentity) {
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                switch item.status {
                case .readyToPlay:
                    self.emitPrepared(for: item, identity: identity)
                case .failed:
                    self.eventHandler?(.failed(identity, .engine(item.error?.localizedDescription ?? "Playback failed.")))
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }
        bufferObservation = item.observe(\.isPlaybackBufferEmpty, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                self.eventHandler?(.buffering(identity, isBuffering: item.isPlaybackBufferEmpty))
            }
        }
        likelyToKeepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity, item.isPlaybackLikelyToKeepUp else { return }
                self.eventHandler?(.buffering(identity, isBuffering: false))
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                self.eventHandler?(.ended(identity, position: self.currentPosition()))
            }
        }
    }

    private func emitPrepared(for item: AVPlayerItem, identity: PlaybackIdentity) {
        guard self.identity == identity, !didEmitPrepared else { return }
        didEmitPrepared = true
        let seconds = CMTimeGetSeconds(item.duration)
        let duration = seconds.isFinite && seconds > 0 ? seconds : nil
        eventHandler?(.prepared(identity, duration: duration))
        if pendingAutoplay {
            player.playImmediately(atRate: Float(pendingRate))
            eventHandler?(.transport(identity, isPlaying: true))
        } else {
            eventHandler?(.transport(identity, isPlaying: false))
        }
    }

    private func resetItemObservers() {
        statusObservation?.invalidate()
        statusObservation = nil
        bufferObservation?.invalidate()
        bufferObservation = nil
        likelyToKeepUpObservation?.invalidate()
        likelyToKeepUpObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }
}
