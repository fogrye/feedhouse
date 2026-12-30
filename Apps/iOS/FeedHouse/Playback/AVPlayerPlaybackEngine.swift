import AVFoundation
import Foundation
import FeedHouseCore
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
    /// The file's own timeline against the one reported: only a Megaphone session differs. Every conversion goes
    /// through it.
    private var timeline = PlaybackTimeline(map: nil)
    /// The sections of the current item and what to do in them (`SectionCursor`). Where playback goes through them
    /// is decided there; this class only reads the player's time at boundaries and does what the cursor answers.
    private var plan = PlaybackSectionPlan()
    private var cursor = SectionCursor(entries: [])
    private var sectionObserver: Any?
    /// Whether playback is inside a section it speeds up in. The player's rate is then `effectiveRate`.
    private var isSpedUp = false
    /// What a seek or the start landed on, applied once the player can: a skip, when the file opens with a section.
    private var pendingReaction = SectionCursor.Reaction.none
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
            let reason = notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let isDisconnect = reason == AVAudioSession.InterruptionReason.routeDisconnected.rawValue
            Task { @MainActor [weak self] in
                guard let self,
                      let type = AVAudioSession.InterruptionType(rawValue: typeValue)
                else {
                    return
                }
                switch type {
                case .began:
                    self.eventHandler?(.interruptionBegan)
                    // The headphones are gone: nothing will end this one, and it is a pause like any other.
                    if isDisconnect { self.eventHandler?(.interruptionEnded(shouldResume: false)) }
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
        timeline = PlaybackTimeline(map: item.adMap, insertedAds: item.insertedAdAction)
        plan = item.sectionPlan
        cursor = SectionCursor(entries: timeline.entries(for: plan))
        pendingReaction = cursor.landed(at: timeline.session(adFree: position))
        isSpedUp = pendingReaction.speedUp
        // A mapped file that opens with an ad starts after it, so it needs a seek even from 0.
        pendingStartPosition = position > 0 || timeline.session(adFree: 0) > 0 ? position : nil
        pendingSeekGeneration = nil
        seekToken &+= 1
        resumesAfterSeek = false

        let playerItem: AVPlayerItem
        // A mapped session streams directly: the cache keys bytes by URL and a session's layout is its own.
        if let mediaCache, !item.mediaURL.isFileURL, !timeline.isMapped {
            playerItem = AVPlayerItem(asset: mediaCache.asset(for: item.mediaURL))
            directFallbackURL = item.mediaURL
        } else {
            playerItem = AVPlayerItem(url: item.mediaURL)
            directFallbackURL = nil
        }
        installItemObservers(for: playerItem, identity: identity)
        installSectionObserver(for: playerItem)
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
        installSectionObserver(for: playerItem)
        player.replaceCurrentItem(with: playerItem)
    }

    func play(rate: Double) {
        pendingAutoplay = true
        pendingRate = rate
        guard player.currentItem?.status == .readyToPlay, let identity else { return }
        player.playImmediately(atRate: Float(effectiveRate))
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
            player.rate = Float(effectiveRate)
        }
    }

    /// The listener's speed, or the speed-up rate when that is faster and playback is in a section it speeds up in.
    private var effectiveRate: Double {
        isSpedUp ? max(pendingRate, plan.speedUpRate) : pendingRate
    }

    private func setSpeedUp(_ spedUp: Bool) {
        guard isSpedUp != spedUp else { return }
        isSpedUp = spedUp
        if player.rate != 0 {
            player.rate = Float(effectiveRate)
        }
    }

    func seek(to position: TimeInterval, identity: PlaybackIdentity, seekGeneration: UInt64) {
        guard self.identity == identity else { return }
        // Where a seek lands is the listener's own choice: a section it lands inside is left alone.
        pendingReaction = cursor.landed(at: timeline.session(adFree: position))
        isSpedUp = pendingReaction.speedUp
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
        seekPlayer(toAdFree: position) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.identity == identity else { return }
                // A newer seek cancels this one and resumes playback when it lands.
                if token == self.seekToken {
                    if self.resumesAfterSeek {
                        self.resumesAfterSeek = false
                        if self.pendingAutoplay {
                            // A paused seek lands before the new audio arrives; play() waits for it,
                            // which reports buffering instead of silently "playing" an empty buffer.
                            self.player.defaultRate = Float(self.effectiveRate)
                            self.player.play()
                            self.updateBuffering()
                        }
                    }
                    self.applyPendingReaction()
                }
                self.eventHandler?(.seekCompleted(identity, seekGeneration: seekGeneration, position: position, succeeded: finished))
            }
        }
    }

    func stop() {
        pendingAutoplay = false
        pendingStartPosition = nil
        pendingSeekGeneration = nil
        seekToken &+= 1
        resumesAfterSeek = false
        resetItemObservers()
        player.pause()
        emittedBuffering = nil
        player.replaceCurrentItem(with: nil)
        directFallbackURL = nil
        identity = nil
        isSpedUp = false
        pendingReaction = .none
        plan = PlaybackSectionPlan()
        cursor = SectionCursor(entries: [])
    }

    func currentPosition() -> TimeInterval? {
        if let pendingStartPosition { return pendingStartPosition }
        guard player.currentItem != nil else { return nil }
        let seconds = CMTimeGetSeconds(player.currentTime())
        return seconds.isFinite ? timeline.adFree(session: seconds) : nil
    }

    /// `position` is on the reported timeline; the player is given the file's.
    private func seekPlayer(toAdFree position: TimeInterval, completion: @escaping @Sendable (Bool) -> Void) {
        let time = CMTime(seconds: timeline.session(adFree: position), preferredTimescale: 600)
        if timeline.isMapped {
            // Exact, so a seek out of an ad never lands inside it.
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: completion)
        } else {
            player.seek(to: time, completionHandler: completion)
        }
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
            let seconds = CMTimeGetSeconds(time)
            Task { @MainActor [weak self] in
                guard let self, let identity = self.identity else { return }
                self.eventHandler?(.time(identity, self.timeline.adFree(session: seconds)))
            }
        }
    }

    /// Sections are acted on as playback reaches them: boundaries at each section's start and at the end of each one
    /// that speeds up; nothing polls. A skip is the engine's own seek, not one anyone asked for, so it reports
    /// nothing; times reported meanwhile stay at the ad-free time of the cut.
    private func installSectionObserver(for item: AVPlayerItem) {
        removeSectionObserver()
        let boundaries = cursor.boundaries
        guard !boundaries.isEmpty else { return }
        let times = boundaries.map { NSValue(time: CMTime(seconds: $0, preferredTimescale: 600)) }
        sectionObserver = player.addBoundaryTimeObserver(forTimes: times, queue: .main) { [weak self, weak item] in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.player.currentItem === item else { return }
                self.sectionBoundaryReached()
            }
        }
    }

    private func removeSectionObserver() {
        if let sectionObserver {
            player.removeTimeObserver(sectionObserver)
            self.sectionObserver = nil
        }
    }

    private func sectionBoundaryReached() {
        let now = CMTimeGetSeconds(player.currentTime())
        guard now.isFinite else { return }
        let reaction = cursor.reached(at: now)
        if let end = reaction.skipTo { skip(toSession: end) }
        setSpeedUp(reaction.speedUp)
    }

    private func skip(toSession end: TimeInterval) {
        player.seek(to: CMTime(seconds: end, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The skip a seek or the start landed on, once the player is ready for it.
    private func applyPendingReaction() {
        let reaction = pendingReaction
        pendingReaction = .none
        if let end = reaction.skipTo { skip(toSession: end) }
    }

    func updateSections(_ plan: PlaybackSectionPlan, identity: PlaybackIdentity) {
        guard self.identity == identity, plan != self.plan, let item = player.currentItem else { return }
        self.plan = plan
        timeline = PlaybackTimeline(map: timeline.map, insertedAds: plan.insertedAds)
        cursor = SectionCursor(entries: timeline.entries(for: plan))
        // Wherever playback is now is the listener's own place: only sections reached from here on apply.
        if let pendingStartPosition {
            pendingReaction = cursor.landed(at: timeline.session(adFree: pendingStartPosition))
            isSpedUp = pendingReaction.speedUp
        } else {
            let playhead = CMTimeGetSeconds(player.currentTime())
            if playhead.isFinite {
                pendingReaction = cursor.landed(at: playhead)
                applyPendingReaction()
                setSpeedUp(false)
            }
        }
        installSectionObserver(for: item)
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
        let duration = seconds.isFinite && seconds > 0 ? timeline.adFree(session: seconds) : nil
        eventHandler?(.prepared(identity, duration: duration))
        guard let start = pendingStartPosition else {
            startIfPending(identity: identity)
            return
        }
        let seekGeneration = pendingSeekGeneration
        seekPlayer(toAdFree: start) { [weak self] finished in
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
        applyPendingReaction()
        if pendingAutoplay {
            player.playImmediately(atRate: Float(effectiveRate))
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
        removeSectionObserver()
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
