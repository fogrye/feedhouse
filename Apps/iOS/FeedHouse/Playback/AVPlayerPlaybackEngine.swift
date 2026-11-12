import AVFoundation
import Foundation
import OSLog

@MainActor
final class AVPlayerPlaybackEngine: PlaybackEngine {
    var eventHandler: (@MainActor (PlaybackEngineEvent) -> Void)?

    private let player = AVPlayer()
    private let mediaCache: MediaCache?
    /// A streamed item plays through the cache; if that fails, it gets one more try streamed directly.
    private var directFallbackURL: URL?
    private var identity: PlaybackIdentity?
    private var pendingAutoplay = false
    private var pendingRate = 1.0
    private var didEmitPrepared = false
    // AVPlayer drops seeks issued before a streamed item is ready; apply them once it is.
    private var pendingStartPosition: TimeInterval?
    private var pendingSeekGeneration: UInt64?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var bufferObservation: NSKeyValueObservation?
    private var likelyToKeepUpObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var emittedBuffering: Bool?
    // AVPlayer keeps playing the old audio until a seek lands, so seeks silence it and the latest one resumes it.
    private var seekToken: UInt64 = 0
    private var resumesAfterSeek = false

    init(mediaCache: MediaCache? = nil) {
        self.mediaCache = mediaCache
        // Streamed episodes play through the cache's custom-scheme resource loader, which AirPlay Video can't use:
        // an Apple TV on its own would get the player's URL handoff and fail. Audio-only AirPlay streams from here,
        // like a HomePod or a group of receivers already does.
        player.allowsExternalPlayback = false
        configureAudioSession()
        installTimeObserver()
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updateBuffering()
            }
        }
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
        timeControlObservation?.invalidate()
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
        emittedBuffering = nil
        pendingStartPosition = position > 0 ? position : nil
        pendingSeekGeneration = nil
        seekToken &+= 1
        resumesAfterSeek = false

        let playerItem: AVPlayerItem
        if let mediaCache, !item.mediaURL.isFileURL {
            playerItem = AVPlayerItem(asset: mediaCache.asset(for: item.mediaURL))
            directFallbackURL = item.mediaURL
        } else {
            playerItem = AVPlayerItem(url: item.mediaURL)
            directFallbackURL = nil
        }
        installItemObservers(for: playerItem, identity: identity)
        player.replaceCurrentItem(with: playerItem)
    }

    private func streamDirectly(_ url: URL, identity: PlaybackIdentity) {
        let position = currentPosition() ?? 0
        resetItemObservers()
        directFallbackURL = nil
        didEmitPrepared = false
        pendingStartPosition = position > 0 ? position : nil
        seekToken &+= 1
        resumesAfterSeek = false
        let playerItem = AVPlayerItem(url: url)
        installItemObservers(for: playerItem, identity: identity)
        player.replaceCurrentItem(with: playerItem)
    }

    func play(rate: Double) {
        pendingAutoplay = true
        pendingRate = rate
        guard player.currentItem?.status == .readyToPlay, let identity else { return }
        player.playImmediately(atRate: Float(rate))
        eventHandler?(.transport(identity, isPlaying: true))
        updateBuffering()
    }

    func pause() {
        pendingAutoplay = false
        player.pause()
        updateBuffering()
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
        guard player.currentItem?.status == .readyToPlay else {
            pendingStartPosition = position
            pendingSeekGeneration = seekGeneration
            return
        }
        seekToken &+= 1
        let token = seekToken
        if player.rate != 0 {
            resumesAfterSeek = true
            player.pause()
        }
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600)) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                // A newer seek cancels this one and resumes playback when it lands.
                if token == self.seekToken, self.resumesAfterSeek {
                    self.resumesAfterSeek = false
                    if self.pendingAutoplay {
                        // A paused seek lands before the new audio arrives; play() waits for it,
                        // which reports buffering instead of silently "playing" an empty buffer.
                        self.player.defaultRate = Float(self.pendingRate)
                        self.player.play()
                        self.updateBuffering()
                    }
                }
                self.eventHandler?(.seekCompleted(identity, seekGeneration: seekGeneration, position: position, succeeded: finished))
            }
        }
    }

    func stop() {
        pendingAutoplay = false
        seekToken &+= 1
        resumesAfterSeek = false
        resetItemObservers()
        player.pause()
        emittedBuffering = nil
        player.replaceCurrentItem(with: nil)
        directFallbackURL = nil
        identity = nil
    }

    func currentPosition() -> TimeInterval? {
        if let pendingStartPosition { return pendingStartPosition }
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? seconds : nil
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        } catch {
            // AVPlayer can still play with the system's existing audio session configuration; say so in the log.
            Logger.playback.error("audio session category failed: \(error.localizedDescription, privacy: .public)")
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
                guard let self, self.identity == identity, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.emitPrepared(for: item, identity: identity)
                case .failed:
                    if let url = self.directFallbackURL {
                        self.streamDirectly(url, identity: identity)
                        return
                    }
                    self.pendingAutoplay = false
                    self.updateBuffering()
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
                guard let self, self.identity == identity, self.player.currentItem === item else { return }
                self.updateBuffering()
            }
        }
        likelyToKeepUpObservation = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity, self.player.currentItem === item else { return }
                self.updateBuffering()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity, self.player.currentItem === item else { return }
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
        guard let start = pendingStartPosition else {
            startIfPending(identity: identity)
            return
        }
        let seekGeneration = pendingSeekGeneration
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity, self.player.currentItem === item else { return }
                self.pendingStartPosition = nil
                self.pendingSeekGeneration = nil
                if let seekGeneration {
                    self.eventHandler?(.seekCompleted(
                        identity, seekGeneration: seekGeneration, position: start, succeeded: finished
                    ))
                }
                self.startIfPending(identity: identity)
            }
        }
    }

    private func startIfPending(identity: PlaybackIdentity) {
        if pendingAutoplay {
            player.playImmediately(atRate: Float(pendingRate))
            eventHandler?(.transport(identity, isPlaying: true))
            updateBuffering()
        } else {
            eventHandler?(.transport(identity, isPlaying: false))
        }
    }

    private func updateBuffering() {
        guard let identity, let item = player.currentItem else { return }
        let waiting = pendingAutoplay && item.status != .failed
            && (player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                || (player.timeControlStatus == .playing && item.isPlaybackBufferEmpty
                    && !item.isPlaybackLikelyToKeepUp))
        guard emittedBuffering != waiting else { return }
        if waiting || emittedBuffering == true {
            eventHandler?(.buffering(identity, isBuffering: waiting))
        }
        emittedBuffering = waiting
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
