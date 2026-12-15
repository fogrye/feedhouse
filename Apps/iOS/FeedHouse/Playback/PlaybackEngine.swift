import Foundation
import FeedHouseCore

/// What the engine plays. With an `adMap` the file is a Megaphone session: the engine reports and accepts positions on
/// the ad-free timeline and applies `insertedAdAction` to the inserted ads. `sections` are the episode's promotions
/// on the ad-free timeline with what to do in each; playback speeds up in a section at `speedUpRate` or skips it.
struct PlaybackEngineItem: Sendable, Equatable {
    let episodeID: EpisodeID
    let mediaURL: URL
    let adMap: MegaphoneAdMap?
    let sections: [PlaybackSection]
    let insertedAdAction: SectionAction
    let speedUpRate: Double

    init(
        episodeID: EpisodeID,
        mediaURL: URL,
        adMap: MegaphoneAdMap? = nil,
        sections: [PlaybackSection] = [],
        insertedAdAction: SectionAction = .skip,
        speedUpRate: Double = 2
    ) {
        self.episodeID = episodeID
        self.mediaURL = mediaURL
        self.adMap = adMap
        self.sections = sections
        self.insertedAdAction = insertedAdAction
        self.speedUpRate = speedUpRate
    }

    var sectionPlan: PlaybackSectionPlan {
        PlaybackSectionPlan(sections: sections, insertedAds: insertedAdAction, speedUpRate: speedUpRate)
    }
}

enum PlaybackEngineEvent: Sendable {
    case prepared(PlaybackIdentity, duration: TimeInterval?)
    case transport(PlaybackIdentity, isPlaying: Bool)
    case buffering(PlaybackIdentity, isBuffering: Bool)
    case failed(PlaybackIdentity, PlaybackFailure)
    case time(PlaybackIdentity, TimeInterval)
    case ended(PlaybackIdentity, position: TimeInterval?)
    case seekCompleted(PlaybackIdentity, seekGeneration: UInt64, position: TimeInterval, succeeded: Bool)
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
}

@MainActor
protocol PlaybackEngine: AnyObject {
    var eventHandler: (@MainActor (PlaybackEngineEvent) -> Void)? { get set }

    func replaceCurrentItem(
        with item: PlaybackEngineItem,
        identity: PlaybackIdentity,
        position: TimeInterval,
        rate: Double,
        shouldPlay: Bool
    )
    func play(rate: Double)
    func pause()
    /// The listener's speed. Inside a section that speeds up, playback runs at the larger of this and the plan's
    /// speed-up rate, and goes back to this when it leaves.
    func setRate(_ rate: Double)
    func seek(to position: TimeInterval, identity: PlaybackIdentity, seekGeneration: UInt64)
    func stop()
    func currentPosition() -> TimeInterval?
    /// Changes what the current item does in its sections without restarting playback. Where playback is now counts
    /// as the listener's own choice: nothing is skipped or sped up until it reaches another section.
    func updateSections(_ plan: PlaybackSectionPlan, identity: PlaybackIdentity)
}

@MainActor
final class ManualPlaybackEngine: PlaybackEngine {
    enum Command: Equatable {
        case replace(PlaybackIdentity, position: TimeInterval, rate: Double, shouldPlay: Bool)
        case play(Double)
        case pause
        case setRate(Double)
        case seek(PlaybackIdentity, position: TimeInterval, seekGeneration: UInt64)
        case stop
    }

    var eventHandler: (@MainActor (PlaybackEngineEvent) -> Void)?
    private(set) var commands: [Command] = []
    /// Every item handed to `replaceCurrentItem`, in order.
    private(set) var items: [PlaybackEngineItem] = []
    /// Every plan handed to `updateSections` for the playing item, in order. Kept apart from `commands`.
    private(set) var sectionUpdates: [PlaybackSectionPlan] = []
    private(set) var currentIdentity: PlaybackIdentity?
    private(set) var currentPositionValue: TimeInterval?
    private var automaticallyPrepare: Bool
    private var automaticallyCompleteSeeks: Bool
    /// Like `AVPlayerPlaybackEngine`: `play` before the item is prepared only starts it once `emitPrepared` runs.
    private let playsOnlyWhenPrepared: Bool
    private var isPrepared = false
    private var pendingPlay = false

    init(automaticallyPrepare: Bool = true, automaticallyCompleteSeeks: Bool = true, playsOnlyWhenPrepared: Bool = false) {
        self.automaticallyPrepare = automaticallyPrepare
        self.automaticallyCompleteSeeks = automaticallyCompleteSeeks
        self.playsOnlyWhenPrepared = playsOnlyWhenPrepared
    }

    func replaceCurrentItem(
        with item: PlaybackEngineItem,
        identity: PlaybackIdentity,
        position: TimeInterval,
        rate: Double,
        shouldPlay: Bool
    ) {
        currentIdentity = identity
        currentPositionValue = position
        items.append(item)
        commands.append(.replace(identity, position: position, rate: rate, shouldPlay: shouldPlay))
        isPrepared = automaticallyPrepare
        pendingPlay = shouldPlay
        guard automaticallyPrepare else { return }
        eventHandler?(.prepared(identity, duration: nil))
        eventHandler?(.transport(identity, isPlaying: shouldPlay))
    }

    func play(rate: Double) {
        commands.append(.play(rate))
        pendingPlay = true
        guard let currentIdentity, isPrepared || !playsOnlyWhenPrepared else { return }
        eventHandler?(.transport(currentIdentity, isPlaying: true))
    }

    func pause() {
        commands.append(.pause)
        pendingPlay = false
        guard let currentIdentity else { return }
        eventHandler?(.transport(currentIdentity, isPlaying: false))
    }

    func setRate(_ rate: Double) {
        commands.append(.setRate(rate))
    }

    func seek(to position: TimeInterval, identity: PlaybackIdentity, seekGeneration: UInt64) {
        commands.append(.seek(identity, position: position, seekGeneration: seekGeneration))
        guard automaticallyCompleteSeeks else { return }
        currentPositionValue = position
        eventHandler?(.seekCompleted(identity, seekGeneration: seekGeneration, position: position, succeeded: true))
    }

    func stop() {
        commands.append(.stop)
        currentIdentity = nil
        currentPositionValue = nil
    }

    func currentPosition() -> TimeInterval? {
        currentPositionValue
    }

    func updateSections(_ plan: PlaybackSectionPlan, identity: PlaybackIdentity) {
        guard identity == currentIdentity else { return }
        sectionUpdates.append(plan)
    }

    func setCurrentPositionForTesting(_ position: TimeInterval) {
        currentPositionValue = position
    }

    func emit(_ event: PlaybackEngineEvent) {
        if case let .time(_, position) = event {
            currentPositionValue = position
        }
        eventHandler?(event)
    }

    func emitPrepared(duration: TimeInterval? = nil, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        eventHandler?(.prepared(identity, duration: duration))
        guard playsOnlyWhenPrepared, identity == currentIdentity, !isPrepared else { return }
        isPrepared = true
        eventHandler?(.transport(identity, isPlaying: pendingPlay))
    }

    func emitTransport(isPlaying: Bool, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        eventHandler?(.transport(identity, isPlaying: isPlaying))
    }

    func emitBuffering(_ isBuffering: Bool = true, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        eventHandler?(.buffering(identity, isBuffering: isBuffering))
    }

    func emitFailure(_ failure: PlaybackFailure = .unavailable, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        eventHandler?(.failed(identity, failure))
    }

    func emitTime(_ position: TimeInterval, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        currentPositionValue = position
        eventHandler?(.time(identity, position))
    }

    func emitEnded(position: TimeInterval? = nil, identity: PlaybackIdentity? = nil) {
        guard let identity = identity ?? currentIdentity else { return }
        if let position {
            currentPositionValue = position
        }
        eventHandler?(.ended(identity, position: position))
    }

    func emitSeekCompletion(
        position: TimeInterval,
        seekGeneration: UInt64,
        succeeded: Bool = true,
        identity: PlaybackIdentity? = nil
    ) {
        guard let identity = identity ?? currentIdentity else { return }
        currentPositionValue = position
        eventHandler?(.seekCompleted(
            identity,
            seekGeneration: seekGeneration,
            position: position,
            succeeded: succeeded
        ))
    }

    func emitInterruptionBegan() {
        eventHandler?(.interruptionBegan)
    }

    func emitInterruptionEnded(shouldResume: Bool) {
        eventHandler?(.interruptionEnded(shouldResume: shouldResume))
    }
}
