import Foundation
import PodKnotCore

// swiftlint:disable file_length
@MainActor
// swiftlint:disable:next type_body_length
final class PlaybackController {
    private let library: LibraryStore
    private let downloads: DownloadService?
    private let engine: any PlaybackEngine
    private let now: () -> Date
    private weak var proxy: PlayerProxy?
    private weak var systemAudioBridge: SystemAudioBridge?

    private var current: PlaybackSource?
    private var queue = QueueState<EpisodeID>()
    private var itemGeneration: UInt64 = 0
    private var seekGeneration: UInt64 = 0
    private var remoteSeekGeneration: UInt64?
    private var state: TransportState = .idle
    private var duration: TimeInterval?
    private var position: TimeInterval = 0
    private var rate: Double = 1
    private var failure: PlaybackFailure?
    private var clockRevision: UInt64 = 0
    private var shouldAutoplay = false
    private var wasPlayingBeforeInterruption = false
    private var sleepDeadline: Date?
    private var sleepEndIdentity: PlaybackIdentity?
    private var sleepTask: Task<Void, Never>?
    private var lastPositionPersistence: Date?

    private(set) var projection = PlayerControllerProjection(
        prepared: nil,
        playback: .idle,
        clock: .empty,
        queue: [],
        sleepTimer: .inactive,
        actionError: nil
    )
    private var actionError: PlayerActionError?

    init(
        library: LibraryStore,
        downloads: DownloadService? = nil,
        engine: any PlaybackEngine,
        now: @escaping () -> Date = Date.init
    ) {
        self.library = library
        self.downloads = downloads
        self.engine = engine
        self.now = now
        engine.eventHandler = { [weak self] event in
            self?.receive(event)
        }
        library.onRemotePlaybackPosition = { [weak self] episodeID, position in
            self?.adoptRemotePlaybackPosition(episodeID, position: position)
        }

        let saved = library.snapshot
        queue = QueueState(current: saved.current, upcoming: saved.queue)
        rate = Self.validRate(saved.rate) ?? 1
        if let deadline = saved.sleepDeadline, deadline > now() {
            sleepDeadline = deadline
        }

        if let episodeID = saved.current, let source = source(for: episodeID) {
            start(source, position: saved.position, shouldPlay: false)
            if saved.sleepEndEpisode == episodeID {
                sleepEndIdentity = identity
                persist()
                publish()
            }
        } else if saved.current != nil || saved.sleepDeadline != nil || saved.sleepEndEpisode != nil {
            persist()
        }
        scheduleSleepTask()
    }

    func bind(_ proxy: PlayerProxy) {
        self.proxy = proxy
        proxy.accept(projection)
    }

    func bind(_ systemAudioBridge: SystemAudioBridge) {
        self.systemAudioBridge = systemAudioBridge
        systemAudioBridge.accept(projection)
    }

    func playEpisode(_ episodeID: EpisodeID) {
        acceptAction()
        guard let source = source(for: episodeID) else {
            reject(.unknownEpisode(episodeID))
            return
        }
        queue = QueueRules.selectCurrent(episodeID, in: queue)
        clearEndOfEpisodeSleepIfNeeded(for: episodeID)
        start(source, position: source.restoredPosition, shouldPlay: true)
    }

    func togglePlayPause() {
        switch state {
        case .loading, .playing:
            pausePlayback()
        case .buffering, .paused:
            resumePlayback()
        case .failed:
            retryPlayback()
        case .idle:
            reject(.noCurrentEpisode)
        }
    }

    func retryPlayback() {
        acceptAction()
        guard state == .failed, let current else {
            reject(.retryUnavailable)
            return
        }
        start(current, position: position, shouldPlay: true)
    }

    func skipBackward() {
        skip(by: -15)
    }

    func skipForward() {
        skip(by: 30)
    }

    func seek(to target: TimeInterval) {
        acceptAction()
        guard target.isFinite else {
            reject(.invalidSeek)
            return
        }
        guard let identity, let duration else {
            reject(.durationUnavailable)
            return
        }
        remoteSeekGeneration = nil
        seekGeneration &+= 1
        engine.seek(
            to: ProgressRules.clampedPosition(target, duration: duration),
            identity: identity,
            seekGeneration: seekGeneration
        )
    }

    func setRate(_ rate: Double) {
        acceptAction()
        guard let rate = Self.validRate(rate) else {
            reject(.invalidRate)
            return
        }
        self.rate = rate
        engine.setRate(rate)
        persist()
        publish()
    }

    func setSleepDuration(_ duration: TimeInterval) {
        acceptAction()
        guard duration.isFinite, duration > 0 else {
            reject(.invalidSleepDuration)
            return
        }
        guard current != nil else {
            reject(.noCurrentEpisode)
            return
        }
        sleepEndIdentity = nil
        sleepDeadline = now().addingTimeInterval(duration)
        persist()
        publish()
        scheduleSleepTask()
    }

    func setSleepEndOfEpisode() {
        acceptAction()
        guard let identity else {
            reject(.noCurrentEpisode)
            return
        }
        sleepDeadline = nil
        sleepEndIdentity = identity
        sleepTask?.cancel()
        sleepTask = nil
        persist()
        publish()
    }

    func cancelSleepTimer() {
        acceptAction()
        sleepDeadline = nil
        sleepEndIdentity = nil
        sleepTask?.cancel()
        sleepTask = nil
        persist()
        publish()
    }

    func playNext(_ episodeID: EpisodeID) {
        mutateQueue(episodeID) { QueueRules.playNext($0, in: self.queue) }
    }

    func addToQueue(_ episodeID: EpisodeID) {
        mutateQueue(episodeID) { QueueRules.append($0, in: self.queue) }
    }

    func playQueued(_ episodeID: EpisodeID) {
        acceptAction()
        guard queue.upcoming.contains(episodeID), let source = source(for: episodeID) else {
            reject(.unknownEpisode(episodeID))
            return
        }
        queue = QueueRules.selectCurrent(episodeID, in: queue)
        clearEndOfEpisodeSleepIfNeeded(for: episodeID)
        start(source, position: source.restoredPosition, shouldPlay: true)
    }

    func removeQueue(_ episodeID: EpisodeID) {
        acceptAction()
        queue = QueueRules.remove(episodeID, from: queue)
        persist()
        publish()
    }

    func moveQueue(from source: Int, to destination: Int) {
        acceptAction()
        queue = QueueRules.move(from: source, to: destination, in: queue)
        persist()
        publish()
    }

    func clearQueue() {
        acceptAction()
        queue = QueueRules.clear(in: queue)
        persist()
        publish()
    }

    func saveForBackground() {
        if remoteSeekGeneration != seekGeneration, let enginePosition = engine.currentPosition() {
            updatePosition(enginePosition)
        }
        persist()
        publish()
    }

    func refreshSleepTimer() {
        guard let sleepDeadline else {
            return
        }
        guard now() >= sleepDeadline else {
            publish()
            scheduleSleepTask()
            return
        }
        expireSleepTimer()
    }

    private var identity: PlaybackIdentity? {
        current.map { PlaybackIdentity(episodeID: $0.episodeID, itemGeneration: itemGeneration) }
    }

    private func start(_ source: PlaybackSource, position: TimeInterval, shouldPlay: Bool) {
        if let current, current.episodeID != source.episodeID {
            if remoteSeekGeneration != seekGeneration, let enginePosition = engine.currentPosition() {
                updatePosition(enginePosition)
            }
            persist()
        }
        let rebindEndOfEpisodeSleep = sleepEndIdentity?.episodeID == source.episodeID
        itemGeneration &+= 1
        seekGeneration &+= 1
        remoteSeekGeneration = nil
        current = source
        duration = Self.validDuration(source.duration)
        self.position = ProgressRules.clampedPosition(position, duration: duration)
        state = .loading
        failure = nil
        shouldAutoplay = shouldPlay
        clockRevision &+= 1
        if rebindEndOfEpisodeSleep {
            sleepEndIdentity = identity
        } else {
            clearEndOfEpisodeSleepIfNeeded(for: source.episodeID)
        }
        publish()
        guard let identity else { return }
        engine.replaceCurrentItem(
            with: PlaybackEngineItem(episodeID: source.episodeID, mediaURL: source.mediaURL),
            identity: identity,
            position: self.position,
            rate: rate,
            shouldPlay: shouldPlay
        )
        persist()
    }

    func pausePlayback() {
        acceptAction()
        guard current != nil else {
            reject(.noCurrentEpisode)
            return
        }
        shouldAutoplay = false
        engine.pause()
        state = .paused
        saveForBackground()
    }

    func resumePlayback() {
        acceptAction()
        guard current != nil else {
            reject(.noCurrentEpisode)
            return
        }
        if let sleepDeadline, now() >= sleepDeadline {
            expireSleepTimer()
            return
        }
        shouldAutoplay = true
        engine.play(rate: rate)
    }

    private func skip(by offset: TimeInterval) {
        acceptAction()
        guard duration != nil else {
            reject(.durationUnavailable)
            return
        }
        seek(to: position + offset)
    }

    private func mutateQueue(_ episodeID: EpisodeID, mutate: (EpisodeID) -> QueueState<EpisodeID>) {
        acceptAction()
        guard source(for: episodeID) != nil else {
            reject(.unknownEpisode(episodeID))
            return
        }
        queue = mutate(episodeID)
        persist()
        publish()
    }

    private func receive(_ event: PlaybackEngineEvent) {
        switch event {
        case .prepared, .transport, .buffering, .failed:
            handleStateEvent(event)
        case let .time(eventIdentity, eventPosition):
            handleTime(identity: eventIdentity, position: eventPosition)
        case let .ended(eventIdentity, eventPosition):
            handleEnd(identity: eventIdentity, position: eventPosition)
        case let .seekCompleted(eventIdentity, eventSeekGeneration, eventPosition, succeeded):
            handleSeekCompletion(
                identity: eventIdentity,
                seekGeneration: eventSeekGeneration,
                position: eventPosition,
                succeeded: succeeded
            )
        case .interruptionBegan:
            wasPlayingBeforeInterruption = state == .playing
            shouldAutoplay = false
            engine.pause()
            state = .paused
            saveForBackground()
        case let .interruptionEnded(shouldResume):
            defer { wasPlayingBeforeInterruption = false }
            guard shouldResume, wasPlayingBeforeInterruption else { return }
            resumePlayback()
        }
    }

    private func handleStateEvent(_ event: PlaybackEngineEvent) {
        switch event {
        case let .prepared(eventIdentity, eventDuration):
            handlePrepared(identity: eventIdentity, duration: eventDuration)
        case let .transport(eventIdentity, isPlaying):
            handleTransport(identity: eventIdentity, isPlaying: isPlaying)
        case let .buffering(eventIdentity, isBuffering):
            handleBuffering(identity: eventIdentity, isBuffering: isBuffering)
        case let .failed(eventIdentity, playbackFailure):
            handleFailure(identity: eventIdentity, failure: playbackFailure)
        default:
            return
        }
    }

    private func handlePrepared(identity eventIdentity: PlaybackIdentity, duration eventDuration: TimeInterval?) {
        guard isCurrent(eventIdentity) else { return }
        duration = Self.validDuration(eventDuration)
        updatePosition(position)
        publish()
    }

    private func handleTransport(identity eventIdentity: PlaybackIdentity, isPlaying: Bool) {
        guard isCurrent(eventIdentity) else { return }
        state = isPlaying ? .playing : .paused
        if !isPlaying {
            shouldAutoplay = false
        }
        publish()
    }

    private func handleBuffering(identity eventIdentity: PlaybackIdentity, isBuffering: Bool) {
        guard isCurrent(eventIdentity) else { return }
        state = isBuffering ? .buffering : (shouldAutoplay ? .playing : .paused)
        publish()
    }

    private func handleFailure(identity eventIdentity: PlaybackIdentity, failure playbackFailure: PlaybackFailure) {
        guard isCurrent(eventIdentity) else { return }
        state = .failed
        failure = playbackFailure
        shouldAutoplay = false
        persist()
        publish()
    }

    private func handleTime(identity eventIdentity: PlaybackIdentity, position eventPosition: TimeInterval) {
        guard isCurrent(eventIdentity) else { return }
        if updatePosition(eventPosition), shouldPersistTimePosition() {
            persist()
        }
        refreshSleepTimer()
        publish()
    }

    private func adoptRemotePlaybackPosition(_ episodeID: EpisodeID, position: TimeInterval) {
        guard current?.episodeID == episodeID, let identity else { return }
        updatePosition(position)
        seekGeneration &+= 1
        remoteSeekGeneration = seekGeneration
        engine.seek(to: self.position, identity: identity, seekGeneration: seekGeneration)
        publish()
    }

    private func handleSeekCompletion(
        identity eventIdentity: PlaybackIdentity,
        seekGeneration eventSeekGeneration: UInt64,
        position eventPosition: TimeInterval,
        succeeded: Bool
    ) {
        guard isCurrent(eventIdentity), eventSeekGeneration == seekGeneration else { return }
        let isRemoteSeek = eventSeekGeneration == remoteSeekGeneration
        remoteSeekGeneration = nil
        if succeeded {
            updatePosition(eventPosition)
            acceptAction()
            if !isRemoteSeek {
                persist()
            }
            publish()
        } else {
            reject(.seekFailed)
        }
    }

    private func handleEnd(identity eventIdentity: PlaybackIdentity, position eventPosition: TimeInterval?) {
        guard isCurrent(eventIdentity), let current else { return }
        updatePosition(eventPosition ?? duration ?? position)
        if sleepEndIdentity == eventIdentity {
            expireSleepTimer()
            return
        }
        guard let duration, ProgressRules.isComplete(position: position, duration: duration) else {
            shouldAutoplay = false
            state = .paused
            engine.pause()
            persist()
            publish()
            return
        }

        persist()
        let completed = QueueRules.complete(current.episodeID, position: position, duration: duration, in: queue)
        guard let nextID = completed.current, nextID != current.episodeID, let next = source(for: nextID) else {
            stopPlayback()
            return
        }
        queue = completed
        start(next, position: next.restoredPosition, shouldPlay: true)
    }

    private func stopPlayback() {
        itemGeneration &+= 1
        seekGeneration &+= 1
        remoteSeekGeneration = nil
        current = nil
        queue = QueueState()
        duration = nil
        position = 0
        state = .idle
        failure = nil
        shouldAutoplay = false
        sleepDeadline = nil
        sleepEndIdentity = nil
        sleepTask?.cancel()
        sleepTask = nil
        clockRevision &+= 1
        engine.stop()
        persist()
        publish()
    }

    @discardableResult
    private func updatePosition(_ candidate: TimeInterval) -> Bool {
        let normalized = ProgressRules.clampedPosition(candidate, duration: duration)
        guard normalized != position else { return false }
        position = normalized
        clockRevision &+= 1
        return true
    }

    private func shouldPersistTimePosition() -> Bool {
        guard let lastPositionPersistence else { return true }
        return now().timeIntervalSince(lastPositionPersistence) >= 60
    }

    private func expireSleepTimer() {
        sleepDeadline = nil
        sleepEndIdentity = nil
        sleepTask?.cancel()
        sleepTask = nil
        shouldAutoplay = false
        if remoteSeekGeneration != seekGeneration, let enginePosition = engine.currentPosition() {
            updatePosition(enginePosition)
        }
        engine.pause()
        if current != nil {
            state = .paused
        }
        persist()
        publish()
    }

    private func scheduleSleepTask() {
        sleepTask?.cancel()
        guard let sleepDeadline else { return }
        let remaining = max(0, sleepDeadline.timeIntervalSince(now()))
        let nanoseconds = UInt64(max(1, min(remaining, 1) * 1_000_000_000))
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.refreshSleepTimer()
        }
    }

    private func clearEndOfEpisodeSleepIfNeeded(for episodeID: EpisodeID) {
        guard let sleepEndIdentity, sleepEndIdentity.episodeID != episodeID else { return }
        self.sleepEndIdentity = nil
    }

    private func isCurrent(_ identity: PlaybackIdentity) -> Bool {
        self.identity == identity
    }

    private func acceptAction() {
        guard actionError != nil else { return }
        actionError = nil
    }

    private func reject(_ error: PlayerActionError) {
        actionError = error
        publish()
    }

    private func persist() {
        let positionChanged = library.snapshot.current != current?.episodeID || library.snapshot.position != position
        do {
            try library.setPlaybackState(
                current: current?.episodeID,
                position: position,
                queue: queue.upcoming,
                rate: rate,
                sleepDeadline: sleepDeadline,
                sleepEndEpisode: sleepEndIdentity?.episodeID
            )
            if positionChanged {
                lastPositionPersistence = now()
            }
        } catch {
            actionError = .persistenceFailed
        }
    }

    private func publish() {
        let prepared = current.flatMap { source in
            identity.map {
                PlayerPreparedInput(
                    identity: $0,
                    title: source.title,
                    podcastTitle: source.podcastTitle,
                    description: source.description,
                    author: source.author,
                    publicationDate: source.publicationDate,
                    duration: source.duration,
                    artworkURL: source.artworkURL,
                    chapters: source.chapters
                )
            }
        }
        let playback = PlaybackProjection(
            identity: identity,
            state: state,
            duration: duration,
            rate: rate,
            failure: failure
        )
        let clock = ClockProjection(identity: identity, position: position, revision: clockRevision)
        let queue = queue.upcoming.compactMap { queueRow(for: $0) }
        let sleepTimer: SleepTimerProjection
        if let sleepDeadline {
            sleepTimer = .duration(
                deadline: sleepDeadline,
                remaining: max(0, sleepDeadline.timeIntervalSince(now()))
            )
        } else if let sleepEndIdentity {
            sleepTimer = .endOfEpisode(sleepEndIdentity)
        } else {
            sleepTimer = .inactive
        }
        projection = PlayerControllerProjection(
            prepared: prepared,
            playback: playback,
            clock: clock,
            queue: queue,
            sleepTimer: sleepTimer,
            actionError: actionError
        )
        proxy?.accept(projection)
        systemAudioBridge?.accept(projection)
    }

    private func queueRow(for episodeID: EpisodeID) -> QueueRowProjection? {
        let snapshot = library.snapshot
        guard let episode = snapshot.episodes.first(where: { $0.id == episodeID }) else { return nil }
        let podcast = snapshot.podcasts.first { $0.feedID == episodeID.feedID }
        return QueueRowProjection(
            episodeID: episodeID,
            title: episode.title,
            podcastTitle: podcast?.title ?? episode.author ?? "",
            artworkURL: episode.artworkURL ?? podcast?.artworkURL
        )
    }

    private func source(for episodeID: EpisodeID) -> PlaybackSource? {
        guard let episode = library.episode(id: episodeID) else { return nil }
        let podcast = library.podcast(feedID: episodeID.feedID)
        return PlaybackSource(
            episodeID: episodeID,
            title: episode.title,
            podcastTitle: podcast?.title ?? episode.author ?? "",
            description: episode.description,
            author: episode.author,
            publicationDate: episode.publicationDate,
            artworkURL: episode.artworkURL ?? podcast?.artworkURL,
            mediaURL: downloads?.localURL(for: episodeID) ?? episode.enclosureURL,
            duration: episode.duration,
            chapters: episode.chapters,
            restoredPosition: ProgressRules.restoredPosition(episode.progress, duration: episode.duration)
        )
    }

    private static func validDuration(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, ProgressRules.hasKnownDuration(duration) else { return nil }
        return duration
    }

    private static func validRate(_ rate: Double) -> Double? {
        rate.isFinite && rate > 0 ? rate : nil
    }
}

private struct PlaybackSource {
    let episodeID: EpisodeID
    let title: String
    let podcastTitle: String
    let description: String?
    let author: String?
    let publicationDate: Date?
    let artworkURL: URL?
    let mediaURL: URL
    let duration: TimeInterval?
    let chapters: [Chapter]
    let restoredPosition: TimeInterval
}
