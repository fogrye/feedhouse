import Foundation
import PodKnotCore
import UIKit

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
    private var interruptedPositions: [EpisodeID: TimeInterval] = [:]
    private var itemGeneration: UInt64 = 0
    private var seekGeneration: UInt64 = 0
    private var state: TransportState = .idle
    private var duration: TimeInterval?
    private var pendingUserSeekGeneration: UInt64?
    private var remoteResumeSeekGeneration: UInt64?
    private var preferLocalSeekOnResume = false
    private var position: TimeInterval = 0
    private var rate: Double = 1
    private var failure: PlaybackFailure?
    private var clockRevision: UInt64 = 0
    private var shouldAutoplay = false
    private var wasPlayingBeforeInterruption = false
    private var sleepDeadline: Date?
    private var sleepEndIdentity: PlaybackIdentity?
    private var sleepChapterEnd: TimeInterval?
    private var sleepInitialRemaining: TimeInterval?
    private var sleepTask: Task<Void, Never>?
    private var lastPositionPersistence: Date?
    private var persistenceSequence: UInt64 = 0
    private var pendingPersistence: [UInt64: Task<Void, Error>] = [:]
    private var periodicSave: UInt64?
    private var persistenceFailure: Error?
    private var errorRevision: UInt64 = 0
    var onPlaybackBoundary: (() -> Void)?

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

        let saved = library.snapshot
        queue = QueueState(current: saved.current, upcoming: saved.queue)
        rate = Self.validRate(saved.rate) ?? 1
        if let deadline = saved.sleepDeadline, deadline > now() {
            sleepDeadline = deadline
            sleepInitialRemaining = deadline.timeIntervalSince(now())
        }

        if let episodeID = saved.current, let source = source(for: episodeID) {
            start(source, position: saved.position, shouldPlay: false)
            if saved.sleepEndEpisode == episodeID {
                sleepEndIdentity = identity
                sleepInitialRemaining = duration.map { max(0, $0 - position) }
                persist()
                publish()
            }
        } else if saved.current != nil || saved.sleepDeadline != nil || saved.sleepEndEpisode != nil {
            persist()
        }
        scheduleSleepTask()
    }
    func bindPlaybackBoundary(_ callback: @escaping () -> Void) {
        onPlaybackBoundary = callback
    }

    var activeEpisodeID: EpisodeID? {
        guard state == .loading || state == .buffering || state == .playing else { return nil }
        return current?.episodeID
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
        clearEndOfEpisodeSleepIfNeeded(for: episodeID)
        if queue.upcoming.contains(episodeID) {
            start(source, position: source.restoredPosition, shouldPlay: true, selectingQueuedEpisode: true)
        } else {
            queue = QueueRules.selectCurrent(episodeID, in: queue)
            start(source, position: source.restoredPosition, shouldPlay: true)
        }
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
        if advanceFromPausedEnd() { return }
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
        seekGeneration &+= 1
        pendingUserSeekGeneration = seekGeneration
        preferLocalSeekOnResume = state == .paused
        remoteResumeSeekGeneration = nil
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
        sleepChapterEnd = nil
        sleepDeadline = now().addingTimeInterval(duration)
        sleepInitialRemaining = duration
        persist()
        publish()
        scheduleSleepTask()
    }

    func setSleepEndOfChapter() {
        acceptAction()
        guard let identity, let current,
              let chapterEnd = SleepChapterBoundary.next(
                in: current.chapters, after: position, duration: duration
              )
        else {
            reject(.durationUnavailable)
            return
        }
        sleepDeadline = nil
        sleepEndIdentity = identity
        sleepChapterEnd = chapterEnd
        sleepInitialRemaining = chapterEnd - position
        sleepTask?.cancel()
        sleepTask = nil
        persist()
        publish()
    }

    func setSleepEndOfEpisode() {
        acceptAction()
        guard let identity else {
            reject(.noCurrentEpisode)
            return
        }
        sleepDeadline = nil
        sleepEndIdentity = identity
        sleepChapterEnd = nil
        sleepInitialRemaining = duration.map { max(0, $0 - position) }
        sleepTask?.cancel()
        sleepTask = nil
        persist()
        publish()
    }

    func cancelSleepTimer() {
        acceptAction()
        sleepDeadline = nil
        sleepEndIdentity = nil
        sleepChapterEnd = nil
        sleepInitialRemaining = nil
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

    func addToQueue(_ episodeIDs: [EpisodeID]) {
        guard !episodeIDs.isEmpty else { return }
        acceptAction()
        let known = Set(library.snapshot.episodes.map(\.id))
        if let unknown = episodeIDs.first(where: { !known.contains($0) }) {
            reject(.unknownEpisode(unknown))
            return
        }
        let updated = QueueState(current: queue.current, upcoming: queue.upcoming + episodeIDs)
        guard updated != queue else { return }
        queue = updated
        persist()
        publish()
    }

    func playQueued(_ episodeID: EpisodeID) {
        acceptAction()
        guard queue.upcoming.contains(episodeID), let source = source(for: episodeID) else {
            reject(.unknownEpisode(episodeID))
            return
        }
        clearEndOfEpisodeSleepIfNeeded(for: episodeID)
        start(source, position: source.restoredPosition, shouldPlay: true, selectingQueuedEpisode: true)
    }

    func removeQueue(_ episodeID: EpisodeID) {
        guard queue.upcoming.contains(episodeID) else { return }
        acceptAction()
        queue = QueueRules.remove(episodeID, from: queue)
        interruptedPositions.removeValue(forKey: episodeID)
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
        interruptedPositions.removeAll()
        persist()
        publish()
    }

    func saveForBackground() {
        if let enginePosition = engine.currentPosition() {
            updatePosition(enginePosition)
        }
        persist()
        publish()
        notifyPlaybackBoundary()
    }

    func refreshSleepTimer() {
        guard let sleepDeadline else { return }
        guard now() >= sleepDeadline else {
            if sleepTask == nil { scheduleSleepTask() }
            return
        }
        expireSleepTimer()
    }

    private var identity: PlaybackIdentity? {
        current.map { PlaybackIdentity(episodeID: $0.episodeID, itemGeneration: itemGeneration) }
    }

    private func start(
        _ source: PlaybackSource,
        position: TimeInterval,
        shouldPlay: Bool,
        selectingQueuedEpisode: Bool = false,
        capturePreviousPosition: Bool = true
    ) {
        let previous = current
        if capturePreviousPosition, let previous, previous.episodeID != source.episodeID,
           let enginePosition = engine.currentPosition() {
            updatePosition(enginePosition)
        }
        if selectingQueuedEpisode {
            queue = ProgressRules.isComplete(position: self.position, duration: duration)
                ? QueueRules.selectCurrent(source.episodeID, in: queue)
                : QueueRules.selectQueued(source.episodeID, in: queue)
        }
        if let previous, previous.episodeID != source.episodeID {
            if queue.upcoming.contains(previous.episodeID),
               !ProgressRules.isComplete(position: self.position, duration: duration) {
                interruptedPositions[previous.episodeID] = self.position
            } else {
                interruptedPositions.removeValue(forKey: previous.episodeID)
            }
            persist()
            notifyPlaybackBoundary()
        }
        let rebindEndOfEpisodeSleep = sleepEndIdentity?.episodeID == source.episodeID
        let rebindChapterEnd = rebindEndOfEpisodeSleep ? sleepChapterEnd : nil
        itemGeneration &+= 1
        seekGeneration &+= 1
        pendingUserSeekGeneration = nil
        remoteResumeSeekGeneration = nil
        preferLocalSeekOnResume = false
        current = source
        duration = Self.validDuration(source.duration)
        self.position = ProgressRules.clampedPosition(
            interruptedPositions.removeValue(forKey: source.episodeID) ?? position,
            duration: duration
        )
        state = .loading
        failure = nil
        shouldAutoplay = shouldPlay
        clockRevision &+= 1
        if rebindEndOfEpisodeSleep {
            sleepEndIdentity = identity
            sleepChapterEnd = rebindChapterEnd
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
        guard let current else {
            reject(.noCurrentEpisode)
            return
        }
        if let sleepDeadline, now() >= sleepDeadline {
            expireSleepTimer()
            return
        }
        if advanceFromPausedEnd() { return }
        let preferLocalSeek = preferLocalSeekOnResume
        preferLocalSeekOnResume = false
        if state == .paused,
           pendingUserSeekGeneration == nil,
           !preferLocalSeek,
           library.snapshot.current == current.episodeID {
            let savedPosition = ProgressRules.clampedPosition(library.snapshot.position, duration: duration)
            if savedPosition != position, let identity {
                seekGeneration &+= 1
                remoteResumeSeekGeneration = seekGeneration
                shouldAutoplay = true
                engine.seek(to: savedPosition, identity: identity, seekGeneration: seekGeneration)
                publish()
                return
            }
        }
        shouldAutoplay = true
        engine.play(rate: rate)
    }

    @discardableResult
    private func advanceFromPausedEnd() -> Bool {
        guard state == .paused, let current, let duration,
              duration - position < 1,
              let nextID = queue.upcoming.first,
              let next = source(for: nextID)
        else {
            return false
        }
        acceptAction()
        updatePosition(duration)
        queue = QueueRules.complete(current.episodeID, position: duration, duration: duration, in: queue)
        start(next, position: next.restoredPosition, shouldPlay: true, capturePreviousPosition: false)
        return true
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
        guard isCurrent(eventIdentity), remoteResumeSeekGeneration == nil else { return }
        let changed = updatePosition(eventPosition)
        let shouldSave = changed && shouldPersistTimePosition()
        if shouldSave { persist(periodic: true) }
        if let sleepChapterEnd, sleepEndIdentity == eventIdentity, position >= sleepChapterEnd {
            expireSleepTimer()
            return
        }
        if let sleepDeadline, now() >= sleepDeadline {
            expireSleepTimer()
            return
        }
        guard changed else { return }
        let clock = ClockProjection(identity: identity, position: position, revision: clockRevision)
        projection.clock = clock
        if UIApplication.shared.applicationState != .background {
            proxy?.acceptClock(clock)
        }
        // The system advances elapsed time using playback rate; only resync at the
        // persistence checkpoint rather than replacing metadata twice per second.
        if shouldSave { systemAudioBridge?.accept(projection) }
    }

    private func handleSeekCompletion(
        identity eventIdentity: PlaybackIdentity,
        seekGeneration eventSeekGeneration: UInt64,
        position eventPosition: TimeInterval,
        succeeded: Bool
    ) {
        guard isCurrent(eventIdentity), eventSeekGeneration == seekGeneration else { return }
        if remoteResumeSeekGeneration == eventSeekGeneration {
            remoteResumeSeekGeneration = nil
            guard succeeded else {
                shouldAutoplay = false
                reject(.seekFailed)
                return
            }
            updatePosition(eventPosition)
            if let sleepChapterEnd, sleepEndIdentity == eventIdentity, position >= sleepChapterEnd {
                expireSleepTimer()
                return
            }
            publish()
            if shouldAutoplay {
                engine.play(rate: rate)
            }
            return
        }
        if pendingUserSeekGeneration == eventSeekGeneration {
            pendingUserSeekGeneration = nil
        }
        if succeeded {
            updatePosition(eventPosition)
            if let sleepChapterEnd, sleepEndIdentity == eventIdentity, position >= sleepChapterEnd {
                expireSleepTimer()
                return
            }
            acceptAction()
            persist()
            publish()
            notifyPlaybackBoundary()
        } else {
            preferLocalSeekOnResume = false
            reject(.seekFailed)
        }
    }

    private func handleEnd(identity eventIdentity: PlaybackIdentity, position eventPosition: TimeInterval?) {
        guard isCurrent(eventIdentity), let current else { return }
        if let actualEnd = eventPosition.flatMap(Self.validDuration) {
            duration = actualEnd
        }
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
            notifyPlaybackBoundary()
            return
        }

        persist()
        let completed = QueueRules.complete(current.episodeID, position: position, duration: duration, in: queue)
        guard let nextID = completed.current, nextID != current.episodeID, let next = source(for: nextID) else {
            stopPlayback(keepingPosition: true)
            return
        }
        queue = completed
        start(next, position: next.restoredPosition, shouldPlay: true)
    }

    private func stopPlayback(keepingPosition: Bool = false) {
        itemGeneration &+= 1
        seekGeneration &+= 1
        queue = QueueState()
        interruptedPositions.removeAll()
        current = nil
        duration = nil
        if !keepingPosition { position = 0 }
        state = .idle
        failure = nil
        shouldAutoplay = false
        sleepDeadline = nil
        sleepChapterEnd = nil
        sleepEndIdentity = nil
        sleepInitialRemaining = nil
        sleepTask?.cancel()
        sleepTask = nil
        clockRevision &+= 1
        engine.stop()
        persist()
        notifyPlaybackBoundary()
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
        guard periodicSave == nil else { return false }
        guard let lastPositionPersistence else { return true }
        return now().timeIntervalSince(lastPositionPersistence) >= 60
    }

    private func expireSleepTimer() {
        sleepDeadline = nil
        sleepChapterEnd = nil
        sleepEndIdentity = nil
        sleepInitialRemaining = nil
        sleepTask?.cancel()
        sleepTask = nil
        shouldAutoplay = false
        if let enginePosition = engine.currentPosition() {
            updatePosition(enginePosition)
        }
        engine.pause()
        if current != nil {
            state = .paused
        }
        persist()
        notifyPlaybackBoundary()
        publish()
    }

    private func scheduleSleepTask() {
        sleepTask?.cancel()
        guard let sleepDeadline else {
            sleepTask = nil
            return
        }
        let remaining = max(0, sleepDeadline.timeIntervalSince(now()))
        // Sleep until the deadline instead of waking every second during playback.
        let nanoseconds = UInt64(max(1, min(remaining, 86_400) * 1_000_000_000))
        sleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.sleepTask = nil
            self?.refreshSleepTimer()
        }
    }

    private func clearEndOfEpisodeSleepIfNeeded(for episodeID: EpisodeID) {
        guard let sleepEndIdentity, sleepEndIdentity.episodeID != episodeID else { return }
        self.sleepEndIdentity = nil
        self.sleepChapterEnd = nil
        self.sleepInitialRemaining = nil
    }

    private func isCurrent(_ identity: PlaybackIdentity) -> Bool {
        self.identity == identity
    }

    private func acceptAction() {
        errorRevision &+= 1
        guard actionError != nil else { return }
        actionError = nil
    }

    private func reject(_ error: PlayerActionError) {
        errorRevision &+= 1
        actionError = error
        publish()
    }

    private func persist(periodic: Bool = false) {
        let savedIdentity = identity
        let savedRevision = errorRevision
        let positionChanged = library.snapshot.current != current?.episodeID || library.snapshot.position != position
        persistenceSequence &+= 1
        let sequence = persistenceSequence
        let task = library.enqueuePlaybackState(
            current: current?.episodeID,
            position: position,
            queue: queue.upcoming,
            rate: rate,
            sleepDeadline: sleepDeadline,
            sleepEndEpisode: sleepChapterEnd == nil ? sleepEndIdentity?.episodeID : nil
        )
        pendingPersistence[sequence] = task
        if periodic {
            periodicSave = sequence
            // Throttle retries even if storage fails immediately.
            lastPositionPersistence = now()
        }
        Task { @MainActor [weak self] in
            do {
                try await task.value
                guard let self else { return }
                if positionChanged, !periodic { self.lastPositionPersistence = self.now() }
            } catch {
                guard let self else { return }
                // A flush may already have consumed this sequence's failure.
                if self.pendingPersistence[sequence] != nil, self.persistenceFailure == nil {
                    self.persistenceFailure = error
                }
                if self.identity == savedIdentity, self.errorRevision == savedRevision {
                    self.actionError = .persistenceFailed
                    self.publish()
                }
            }
            self?.pendingPersistence.removeValue(forKey: sequence)
            if self?.periodicSave == sequence { self?.periodicSave = nil }
        }
    }

    func flushPersistence() async throws {
        let sequences = pendingPersistence.keys.sorted()
        var firstFailure: Error?
        for sequence in sequences {
            guard let task = pendingPersistence[sequence] else { continue }
            do {
                try await task.value
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
            pendingPersistence.removeValue(forKey: sequence)
            if periodicSave == sequence { periodicSave = nil }
        }
        if let persistenceFailure {
            self.persistenceFailure = nil
            throw persistenceFailure
        }
        if let firstFailure { throw firstFailure }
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
        let queue = queueRows()
        let sleepTimer: SleepTimerProjection
        if let sleepDeadline {
            sleepTimer = .duration(
                deadline: sleepDeadline,
                remaining: max(0, sleepDeadline.timeIntervalSince(now())),
                total: sleepInitialRemaining ?? max(0, sleepDeadline.timeIntervalSince(now()))
            )
        } else if let sleepEndIdentity, let sleepChapterEnd {
            sleepTimer = .endOfChapter(sleepEndIdentity, end: sleepChapterEnd,
                                       total: sleepInitialRemaining ?? max(0, sleepChapterEnd - position))
        } else if let sleepEndIdentity {
            sleepTimer = .endOfEpisode(sleepEndIdentity, total: sleepInitialRemaining)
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

    private func queueRows() -> [QueueRowProjection] {
        guard queue.upcoming.count > 32 else {
            return queue.upcoming.compactMap { queueRow(for: $0) }
        }
        let snapshot = library.snapshot
        let episodes = Dictionary(uniqueKeysWithValues: snapshot.episodes.map { ($0.id, $0) })
        let podcasts = Dictionary(uniqueKeysWithValues: snapshot.podcasts.map { ($0.feedID, $0) })
        return queue.upcoming.compactMap { episodeID in
            guard let episode = episodes[episodeID] else { return nil }
            let podcast = podcasts[episodeID.feedID]
            return QueueRowProjection(
                episodeID: episodeID,
                title: episode.title,
                podcastTitle: podcast?.title ?? episode.author ?? "",
                artworkURL: episode.artworkURL ?? podcast?.artworkURL
            )
        }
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

    private func notifyPlaybackBoundary() {
        onPlaybackBoundary?()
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
