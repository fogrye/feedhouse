import Foundation
import os
import FeedHouseCore
import UIKit

// swiftlint:disable file_length
@MainActor
// swiftlint:disable:next type_body_length
final class PlaybackController {
    private let library: LibraryStore
    private let downloads: DownloadService?
    private let mediaCache: MediaCache?
    private let engine: any PlaybackEngine
    let listeningStatistics: ListeningStatistics
    private let defaultRate: (EpisodeID) -> Double
    private let now: () -> Date
    private weak var proxy: PlayerProxy?
    private weak var systemAudioBridge: SystemAudioBridge?
    private weak var widgetBridge: WidgetBridge?

    private var current: PlaybackSource?
    /// Keeps Up Next in the Up Next plan's order. Weak: the planner is owned by the app runtime and reads this
    /// controller's player.
    weak var queueOrdering: QueueOrdering?
    /// Without a queue ordering (tests, previews), whether the current episode came from Up Next, for this session
    /// only.
    private var currentStartedFromUpNext = false
    /// Finds the Megaphone session behind a streamed enclosure before the engine gets it.
    private let resolveMegaphone: MegaphoneResolution
    /// Sessions found this run, so playing an episode again doesn't repeat the redirect chain. One that stopped
    /// working is dropped when its item fails.
    private var megaphoneSessions: [EpisodeID: MegaphoneSession] = [:]
    /// The session the engine's current item streams; nil for downloads and everything that isn't a Megaphone stream.
    private var itemSession: MegaphoneSession?
    /// A failed session is resolved again once per started item.
    private var didRetryMegaphone = false
    private var itemLoad: Task<Void, Never>?
    /// Where the item starts while its session is still being found; the engine holds nothing until then.
    private var pendingItemPosition: TimeInterval?
    /// Where the episodes' promotions come from, and the listener's settings for them. The engine acts on both; this
    /// class only hands them over, at each item and whenever either changes.
    private let segmentStore: SegmentStore
    private let defaults: UserDefaults
    private var sectionSettings: SectionPlaybackSettings
    /// Each podcast's own choices over `sectionSettings`, by podcast GUID.
    private var sectionOverrides: [String: PodcastSectionOverride]
    /// The segments of the engine's current item, as known so far.
    private var itemSegments: [ListeningSegment] = []
    /// Promotion sections of the current episode for the seek bar and chapter lists.
    private var adMarks: [AdMark] = []
    /// What the engine was last given for the current item.
    private var appliedSectionPlan = PlaybackSectionPlan()
    private var segmentsLoad: Task<Void, Never>?
    private let chaptersStore: ChaptersStore
    private var chaptersLoad: Task<Void, Never>?
    private var chaptersObservation = 0
    private var segmentsObservation = 0
    /// Lengths of the streams episodes timed on a file play: their chapters, segments and transcript timings apply
    /// only to audio of exactly that length.
    private let streamSizes: StreamSizes
    private var streamSizeProbe: Task<Void, Never>?
    private var timelineObservation = 0
    private nonisolated(unsafe) var settingsObserver: NSObjectProtocol?
    private var queue = QueueState<EpisodeID>() {
        didSet {
            // Every path that changes the queue (actions, restore, adopting the Watch's session) ends up ordered by
            // the plan. Assigning inside the observer doesn't run it again.
            let ordered = normalized(queue)
            if ordered != queue { queue = ordered }
            guard queue != oldValue else { return }
            Logger.playback.notice(
                "queue \(oldValue.upcoming.count) → \(self.queue.upcoming.count), current \(self.queue.current?.guid ?? "none", privacy: .private)"
            )
            // Up Next is the listener's "playing next" head only while its episodes are queued or playing.
            queueOrdering?.queueChanged(current: queue.current, upcoming: queue.upcoming)
        }
    }
    /// Up Next as it plays, ahead of what the library has saved.
    var upcoming: [EpisodeID] { queue.upcoming }
    var currentEpisodeID: EpisodeID? { queue.current }
    private var itemGeneration: UInt64 = 0
    private var seekState = PlaybackSeekState()
    private var state: TransportState = .idle {
        didSet {
            if state != oldValue {
                Logger.playback.notice(
                    "\(String(describing: oldValue), privacy: .public) → \(String(describing: self.state), privacy: .public) at \(Int(self.position))s"
                )
                let wasListening = oldValue == .playing || oldValue == .buffering
                if state == .paused, wasListening { onListeningPaused?() }
                if state == .loading || state == .buffering || state == .playing { onListeningResumed?() }
            }
            // Tap-to-play ends when audio plays, or fails.
            guard let playInterval, state == .playing || state == .failed else { return }
            PerformanceSignposts.signposter.endInterval("Play", playInterval)
            self.playInterval = nil
        }
    }
    /// The Instruments interval from asking to play an episode until it plays.
    private var playInterval: OSSignpostIntervalState?
    private var duration: TimeInterval?
    private var observedDuration: TimeInterval?
    private var position: TimeInterval = 0
    private var pausedAt: Date?
    private var sampledPositions: [EpisodeID: TimeInterval] = [:]
    private var rate: Double = 1
    private var failure: PlaybackFailure?
    private var clockRevision: UInt64 = 0
    private var shouldAutoplay = false
    /// The item the engine can start at once; resuming any other item waits on the network. Keyed by identity so
    /// every replaced item starts unready.
    private var preparedIdentity: PlaybackIdentity?
    private var wasPlayingBeforeInterruption = false
    /// The current episode was carried over from another player: it is shown at its position, and its audio is opened
    /// only when the listener plays it.
    private var isLoadDeferred = false
    /// When the carried-over episode was listened to on the other player, until the shared session is dated with it.
    private var carryOverDate: Date?
    private var sleepDeadline: Date?
    private var sleepEndIdentity: PlaybackIdentity?
    private var sleepChapterEnd: TimeInterval?
    private var sleepInitialRemaining: TimeInterval?
    private var sleepTask: Task<Void, Never>?
    private var selection: Task<PlaybackSelection?, Error>?
    private var didReachEnd = false
    private var hasUnpersistedListeningSample = false
    private var pendingReplayGeneration: UInt64?
    private let persistence = PlaybackPersistence()
    private var errorRevision: UInt64 = 0
    var onCompanionClock: (() -> Void)?
    /// Playback stopped at a pause, or started (again): for sending the position soon after a pause that lasts.
    var onListeningPaused: (() -> Void)?
    var onListeningResumed: (() -> Void)?
    /// The audio that plays for an episode timed on a file isn't that file; reported with the length that was found.
    var onTimelineMismatch: ((TimelineMismatch) -> Void)?
    /// The listener changed the speed while an episode was current; never called for start or restore.
    var onRateChosen: ((EpisodeID, Double) -> Void)?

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
        mediaCache: MediaCache? = nil,
        engine: any PlaybackEngine,
        statistics: ListeningStatistics = ListeningStatistics(),
        defaultRate: @escaping (EpisodeID) -> Double = { _ in 1 },
        now: @escaping () -> Date = Date.init,
        resolveMegaphone: @escaping MegaphoneResolution = MegaphoneSessions.live,
        segmentStore: SegmentStore = SegmentStore(),
        chaptersStore: ChaptersStore = .shared,
        streamSizes: StreamSizes = StreamSizes(),
        defaults: UserDefaults = .standard
    ) {
        self.library = library
        self.defaultRate = defaultRate
        self.downloads = downloads
        self.mediaCache = mediaCache
        self.engine = engine
        self.listeningStatistics = statistics
        self.now = now
        self.resolveMegaphone = resolveMegaphone
        self.segmentStore = segmentStore
        self.chaptersStore = chaptersStore
        self.streamSizes = streamSizes
        self.defaults = defaults
        self.sectionSettings = SectionPlaybackSettings(defaults: defaults)
        self.sectionOverrides = PodcastSectionOverride.overrides(in: defaults)
        engine.eventHandler = { [weak self] event in
            self?.receive(event)
        }

        let saved = library.session
        queue = QueueState(current: saved.current, upcoming: saved.queue)
        rate = Self.validRate(saved.rate) ?? 1
        didReachEnd = saved.didReachEnd
        pausedAt = saved.pausedAt
        if let deadline = saved.sleepDeadline, deadline > now() {
            sleepDeadline = deadline
            sleepInitialRemaining = deadline.timeIntervalSince(now())
        }

        if let episodeID = saved.current, let source = source(for: episodeID),
           let episode = library.episode(id: episodeID) {
            let token = PlaybackSessionToken(
                episodeID: episodeID,
                sessionRevision: saved.sessionRevision,
                controlRevision: episode.controlRevision,
                passID: episode.listening.passID
            )
            selection = Task {
                PlaybackSelection(token: token, position: saved.position, didReachEnd: saved.didReachEnd)
            }
            start(source, position: saved.position, shouldPlay: false, restoring: true,
                  defersLoad: defaults.stringArray(forKey: Self.shownEpisodeKey) == Self.shownEpisodeValue(episodeID))
            if saved.sleepEndEpisode == episodeID {
                sleepEndIdentity = identity
                sleepInitialRemaining = duration.map { max(0, $0 - position) }
                persist()
                publish()
            }
        } else {
            if saved.current != nil || saved.sleepDeadline != nil || saved.sleepEndEpisode != nil {
                persist()
            }
            // Nothing to restore into the player, but a saved Up Next still has to reach it.
            publish()
        }
        scheduleSleepTask()
        bindListeningStateChanges()
        // The listener's settings for ads and promotions apply to what is playing as soon as they change.
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sectionSettingsMayHaveChanged() }
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    func bindListeningStateChanges() {
        library.onListeningStateChanged = { [weak self] change in
            self?.handleListeningChange(change)
        }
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

    func bind(_ widgetBridge: WidgetBridge) {
        self.widgetBridge = widgetBridge
        widgetBridge.accept(projection)
    }

    func playEpisode(_ episodeID: EpisodeID, startingAt: TimeInterval? = nil) {
        acceptAction()
        guard let source = source(for: episodeID) else {
            reject(.unknownEpisode(episodeID))
            return
        }
        guard startingAt == nil || startingAt?.isFinite == true else {
            reject(.invalidSeek)
            return
        }
        clearEndOfEpisodeSleepIfNeeded(for: episodeID)
        if let playInterval { PerformanceSignposts.signposter.endInterval("Play", playInterval) }
        playInterval = PerformanceSignposts.signposter.beginInterval("Play")
        let replay = source.isPlayed || (didReachEnd && current?.episodeID == episodeID)
        let startingPosition = startingAt.map { ProgressRules.clampedPosition($0, duration: source.duration) }
            ?? (replay ? 0 : source.restoredPosition)
        // Playing any episode puts the interrupted one back in Up Next when it was started from there; an outside
        // pick is replaced (see `start`).
        let fromUpNext = queue.upcoming.contains(episodeID)
        start(source, position: startingPosition, shouldPlay: true, interruptsCurrent: true, fromUpNext: fromUpNext,
              forceReplay: replay, explicitStart: startingAt != nil)
    }

    func togglePlayPause() {
        switch state {
        case .loading, .playing, .buffering:
            pausePlayback()
        case .paused:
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
        start(source(for: current.episodeID) ?? current, position: position, shouldPlay: true)
    }

    func skipBackward() {
        skip(by: -15)
    }

    func skipForward() {
        if advanceFromPausedEnd() { return }
        skip(by: 30)
    }

    /// Moves on to the first episode in Up Next, as the end of the current one would, but leaves the current one
    /// unplayed at its progress and out of Up Next. A paused player stays paused; with Up Next empty nothing happens.
    func playNextEpisode() {
        if advanceFromPausedEnd() { return }
        guard let current else {
            reject(.noCurrentEpisode)
            return
        }
        acceptAction()
        reorderQueue()
        let advanced = QueueRules.complete(current.episodeID, in: queue)
        guard let nextID = advanced.current, nextID != current.episodeID, let next = source(for: nextID) else { return }
        queueOrdering?.skipped(current.episodeID)
        let wasPlaying = state == .playing || state == .buffering || state == .loading || shouldAutoplay
        clearEndOfEpisodeSleepIfNeeded(for: nextID)
        queue = advanced
        start(next, position: next.isPlayed ? 0 : next.restoredPosition, shouldPlay: wasPlaying, fromUpNext: true)
    }

    func seek(to target: TimeInterval) {
        acceptAction()
        guard target.isFinite else {
            reject(.invalidSeek)
            return
        }
        guard pendingReplayGeneration == nil else {
            reject(.seekFailed)
            return
        }
        guard let identity, let duration else {
            reject(.durationUnavailable)
            return
        }
        statisticsCheckpoint()
        listeningStatistics.suspendForSeek()
        let generation = seekState.beginUser(paused: state == .paused)
        seekEngine(
            to: ProgressRules.clampedPosition(target, duration: duration),
            identity: identity,
            generation: generation
        )
        publish()
    }

    func setRate(_ rate: Double) {
        acceptAction()
        guard let rate = Self.validRate(rate) else {
            reject(.invalidRate)
            return
        }
        statisticsCheckpoint()
        let changed = rate != self.rate
        self.rate = rate
        engine.setRate(rate)
        persist()
        publish()
        if changed, let current { onRateChosen?(current.episodeID, rate) }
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
        let willQueue = queue.current != episodeID && source(for: episodeID) != nil
        if willQueue { queueOrdering?.willPlaceNext(episodeID) }
        mutateQueue(episodeID) { QueueRules.playNext($0, in: self.queue) }
        // While a plan is active, the episode stays ahead of the plan's sections. Recorded once it is queued: the
        // queue prunes head entries that aren't in it.
        if willQueue, queue.upcoming.contains(episodeID) { queueOrdering?.placedNext(episodeID) }
    }

    func addToQueue(_ episodeID: EpisodeID) {
        mutateQueue(episodeID) { QueueRules.append($0, in: self.queue) }
    }

    func addToQueue(_ episodeIDs: [EpisodeID]) {
        guard !episodeIDs.isEmpty else { return }
        acceptAction()
        let unknown = episodeIDs.first { library.episode(id: $0) == nil }
        if let unknown {
            reject(.unknownEpisode(unknown))
            return
        }
        let updated = normalized(QueueState(current: queue.current, upcoming: queue.upcoming + episodeIDs))
        guard updated != queue else { return }
        queue = updated
        persist()
        publish()
    }

    /// Replaces Up Next with `episodeIDs` (Undo of a removal); unknown episodes are left out.
    func restoreUpcoming(_ episodeIDs: [EpisodeID]) {
        acceptAction()
        let updated = normalized(QueueState(current: queue.current,
                                            upcoming: episodeIDs.filter { library.episode(id: $0) != nil }))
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
        start(source, position: source.isPlayed ? 0 : source.restoredPosition,
              shouldPlay: true, interruptsCurrent: true, fromUpNext: true)
    }

    func removeQueue(_ episodeID: EpisodeID) {
        guard queue.upcoming.contains(episodeID) else { return }
        acceptAction()
        queueOrdering?.listenerRemoved([episodeID])
        queue = QueueRules.remove(episodeID, from: queue)
        sampledPositions.removeValue(forKey: episodeID)
        persist()
        publish()
    }

    /// Takes episodes out of Up Next on a source's behalf (it no longer wants them, or one was just marked played).
    /// Not the listener's removal, so nothing is remembered as removed.
    func withdrawFromQueue(_ episodeIDs: Set<EpisodeID>) {
        let remaining = queue.upcoming.filter { !episodeIDs.contains($0) }
        guard remaining.count != queue.upcoming.count else { return }
        queue = QueueState(current: queue.current, upcoming: remaining)
        for id in episodeIDs { sampledPositions.removeValue(forKey: id) }
        persist()
        publish()
    }

    /// Puts `new` where `old` is in Up Next (a catch-up row refilling), or drops `old` if `new` is already queued.
    func replaceQueueEntry(_ old: EpisodeID, with new: EpisodeID) {
        guard let index = queue.upcoming.firstIndex(of: old), library.episode(id: new) != nil else { return }
        var upcoming = queue.upcoming
        if upcoming.contains(new) { upcoming.remove(at: index) } else { upcoming[index] = new }
        queue = QueueState(current: queue.current, upcoming: upcoming)
        sampledPositions.removeValue(forKey: old)
        persist()
        publish()
    }

    /// Moves `episodeID` to where `target` sits now, so it lands after `target` when moving down and before it
    /// when moving up.
    func moveQueue(_ episodeID: EpisodeID, toPositionOf target: EpisodeID) {
        guard let source = queue.upcoming.firstIndex(of: episodeID),
              let destination = queue.upcoming.firstIndex(of: target)
        else { return }
        acceptAction()
        queue = QueueRules.move(from: source, to: destination, in: queue)
        persist()
        publish()
    }

    /// Moves `episodeID` directly ahead of `target`, or to the end without one. Landing first is Play Next, which
    /// an active plan honours; elsewhere the plan may put it back.
    func moveQueue(_ episodeID: EpisodeID, before target: EpisodeID?) {
        guard queue.upcoming.contains(episodeID), target != episodeID else { return }
        let others = queue.upcoming.filter { $0 != episodeID }
        guard let destination = target.map({ others.firstIndex(of: $0) }) ?? others.count else { return }
        if destination > 0 {
            moveQueue(episodeID, toPositionOf: queue.upcoming[destination])
        } else if queue.upcoming.first != episodeID {
            playNext(episodeID)
        }
    }

    /// Another player started or finished `episodeID`: it leaves Up Next and isn't brought back, but unlike a
    /// removal a catch-up it was the row of goes on.
    func removePlayedElsewhere(_ episodeID: EpisodeID) {
        guard queue.upcoming.contains(episodeID) else { return }
        queueOrdering?.playedElsewhere(episodeID)
        withdrawFromQueue([episodeID])
    }

    func clearQueue() {
        acceptAction()
        queueOrdering?.listenerRemoved(queue.upcoming)
        queue = QueueRules.clear(in: queue)
        sampledPositions.removeAll()
        persist()
        publish()
    }

    /// Puts Up Next back in the plan's order after the groups or the plan changed.
    func reorderQueue() {
        let ordered = normalized(queue)
        guard ordered != queue else { return }
        queue = ordered
        persist()
        publish()
    }

    /// Forgets "playing next" episodes that aren't queued or playing, for a plan restored from an earlier run.
    func pruneQueueHead() {
        queueOrdering?.queueChanged(current: queue.current, upcoming: queue.upcoming)
    }

    /// The playing episode is handed to the ordering along with the queue, so rotating groups continue after its
    /// podcast instead of starting a new round with the episodes that remain.
    private func normalized(_ state: QueueState<EpisodeID>) -> QueueState<EpisodeID> {
        guard let queueOrdering, state.upcoming.count > 1 else { return state }
        let ordered = queueOrdering.order(state.upcoming, playing: state.current)
        return ordered == state.upcoming ? state : QueueState(current: state.current, upcoming: ordered)
    }

    /// The Watch's newer copy of the shared session, while this player isn't playing: its episode becomes current,
    /// paused at its saved progress, and its Up Next, less episodes this library doesn't have, replaces this one.
    /// The replaced episode gets no checkpoint: nothing played here since its last one.
    func adoptSession(current episodeID: EpisodeID?, upcoming: [EpisodeID], changedAt: Date) {
        guard activeEpisodeID == nil else { return }
        let known = upcoming.filter { library.episode(id: $0) != nil }
        if let episodeID, episodeID != current?.episodeID, let source = source(for: episodeID) {
            queue = QueueState(current: episodeID, upcoming: known)
            start(source, position: source.restoredPosition, shouldPlay: false, capturePreviousPosition: false,
                  chosenAt: changedAt)
            return
        }
        let updated = normalized(QueueState(current: queue.current, upcoming: known))
        guard updated != queue else { return }
        queue = updated
        persist()
        publish()
    }

    // MARK: Listening carried over from another player

    private static let carriedOverKey = "playback.carriedOverThrough"
    private static let carryOverAge: TimeInterval = 14 * 24 * 3_600
    private static let interruptionHold: TimeInterval = 10 * 60
    /// The episode shown but never opened here, so a relaunch doesn't open it either.
    private static let shownEpisodeKey = "playback.shownEpisode"

    private static func shownEpisodeValue(_ episodeID: EpisodeID) -> [String] {
        [episodeID.feedID.rawValue, episodeID.guid]
    }

    /// Nothing plays here, and nothing the listener just did is still settling.
    private var canCarryOver: Bool {
        // The end of an interruption never comes when another app keeps the audio, so it holds only for a while.
        let isInterrupted = wasPlayingBeforeInterruption
            && pausedAt.map { now().timeIntervalSince($0) < Self.interruptionHold } ?? true
        return (state == .idle || state == .paused) && !shouldAutoplay && !isInterrupted
            && pendingReplayGeneration == nil && seekState.pending == nil && !seekState.awaitingExplicitSelection
    }

    /// While nothing plays here, the player shows what was listened to last on another one: the paused episode moves
    /// to its position there, or that episode takes its place, paused. Nothing is played, opened or saved as
    /// listening, or the players would hand it back and forth. Called after listening was pulled from the server.
    func carryOverListening() async {
        guard canCarryOver else { return }
        if current != nil, defaults.object(forKey: Self.carriedOverKey) == nil {
            // The first pull after the update: the paused episode was chosen before anything here was dated.
            return markChosenHere(at: now())
        }
        let handled = Date(timeIntervalSince1970: defaults.double(forKey: Self.carriedOverKey))
        let oldest = now().addingTimeInterval(-Self.carryOverAge)
        guard let play = try? await library.newestRemotePlay(after: max(handled, oldest)), canCarryOver,
              let source = source(for: play.episodeID), !source.isPlayed else { return }
        defaults.set(play.date.timeIntervalSince1970, forKey: Self.carriedOverKey)
        // It went on elsewhere: a late end of the interruption must not start it here.
        wasPlayingBeforeInterruption = false
        guard current?.episodeID != play.episodeID else {
            guard abs(position - source.restoredPosition) >= 1 else { return }
            // It was last heard then, so a Play soon after starts here and not a rewind earlier.
            pausedAt = play.date
            resetCursor(to: source.restoredPosition, resuming: false)
            persist()
            try? await library.moveSession(of: play.episodeID, to: position)
            return
        }
        Logger.playback.notice("carrying over listening from another player")
        carryOverDate = play.date
        start(source, position: source.restoredPosition, shouldPlay: false, interruptsCurrent: true,
              fromUpNext: queue.upcoming.contains(play.episodeID), capturePreviousPosition: false, defersLoad: true)
    }

    /// The listener chose what is current here, which is newer than any listening elsewhere until `date`. Never
    /// lowered: another device's clock can be ahead of this one's.
    private func markChosenHere(at date: Date) {
        let known = defaults.double(forKey: Self.carriedOverKey)
        defaults.set(max(known, min(date, now()).timeIntervalSince1970.rounded(.down)), forKey: Self.carriedOverKey)
    }

    /// When the current episode was listened to elsewhere, if it was carried over since the last call: the shared
    /// session changed then, not now.
    func takeCarryOverDate() -> Date? {
        defer { carryOverDate = nil }
        return isLoadDeferred ? carryOverDate : nil
    }

    func saveForBackground() {
        statisticsCheckpoint()
        listeningStatistics.flush()
        if pendingReplayGeneration != nil || seekState.awaitingExplicitSelection
            || seekState.suppressTime || seekState.isResetPending
            || seekState.isUserPending || seekState.isResumePending {
            persist()
            publish()
            return
        }
        if (state == .playing || state == .buffering),
           let enginePosition = engine.currentPosition(), updatePosition(enginePosition) {
            hasUnpersistedListeningSample = true
        }
        if hasUnpersistedListeningSample {
            persistCheckpoint(.background)
        } else {
            persist()
        }
        publish()
    }

    func saveAndFlushForBackground() async throws {
        saveForBackground()
        try await flushPersistence()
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
        interruptsCurrent: Bool = false,
        fromUpNext: Bool = false,
        capturePreviousPosition: Bool = true,
        restoring: Bool = false,
        forceReplay: Bool = false,
        explicitStart: Bool = false,
        defersLoad: Bool = false,
        chosenAt: Date? = nil
    ) {
        if !restoring, !defersLoad { markChosenHere(at: chosenAt ?? now()) }
        if !restoring { wasPlayingBeforeInterruption = false }
        statisticsCheckpoint()
        let previous = current
        // An episode only shown here wasn't listened to here, so leaving it saves nothing.
        if capturePreviousPosition, !isLoadDeferred, pendingReplayGeneration != itemGeneration,
           let previous, previous.episodeID != source.episodeID {
            if let enginePosition = engine.currentPosition() { updatePosition(enginePosition) }
            persistCheckpoint(.switchEpisode)
        }
        // Speed belongs to the playback session: another episode starts at its podcast's speed,
        // while retrying, replaying or restoring the same one keeps the speed chosen for it.
        if !restoring, previous?.episodeID != source.episodeID,
           let defaultRate = Self.validRate(defaultRate(source.episodeID)) {
            rate = defaultRate
        }
        let interruptedCompleted = previous != nil
            && ProgressRules.isComplete(position: self.position, duration: observedDuration ?? duration)
        if interruptsCurrent {
            // The interrupted episode goes back into Up Next only when it was started from there: the ordering says
            // where. An outside pick is replaced.
            let interrupted = !didReachEnd && !interruptedCompleted && queue.current != source.episodeID
                ? queue.current : nil
            // The listener didn't choose to replace what was playing here when another player's episode is carried
            // over, so it stays in Up Next. One that was itself only shown isn't theirs to keep.
            let returns = interrupted.map {
                queueOrdering?.keepsInterrupted($0) ?? currentStartedFromUpNext
            } ?? false
            let placedFirst = defersLoad && !isLoadDeferred && !returns ? interrupted : nil
            if let placedFirst { queueOrdering?.willPlaceNext(placedFirst) }
            queue = returns || placedFirst != nil
                ? QueueRules.selectQueued(source.episodeID, in: queue)
                : QueueRules.selectCurrent(source.episodeID, in: queue)
            if let placedFirst { queueOrdering?.placedNext(placedFirst) }
        }
        if !restoring, previous?.episodeID != source.episodeID {
            currentStartedFromUpNext = fromUpNext
            queueOrdering?.playingStarted(source.episodeID, fromUpNext: fromUpNext)
        }
        if let previous, previous.episodeID != source.episodeID {
            if queue.upcoming.contains(previous.episodeID), !interruptedCompleted, !didReachEnd {
                sampledPositions[previous.episodeID] = self.position
            } else {
                sampledPositions.removeValue(forKey: previous.episodeID)
            }
        }
        let resumedPosition = sampledPositions.removeValue(forKey: source.episodeID)
        let rebindEndOfEpisodeSleep = sleepEndIdentity?.episodeID == source.episodeID
        let rebindChapterEnd = rebindEndOfEpisodeSleep ? sleepChapterEnd : nil
        itemGeneration &+= 1
        seekState.invalidate()
        if explicitStart { seekState.beginExplicitSelection() }
        let generation = itemGeneration
        if !restoring { pausedAt = nil }
        current = source
        loadChapters(for: source.episodeID)
        observedDuration = nil
        duration = Self.validDuration(source.duration)
        self.position = !explicitStart && !restoring && (forceReplay || source.isPlayed) ? 0
            : (explicitStart ? nil : resumedPosition) ?? (position.isFinite ? max(0, position) : 0)
        hasUnpersistedListeningSample = false
        isLoadDeferred = defersLoad
        if !restoring {
            defaults.set(defersLoad ? Self.shownEpisodeValue(source.episodeID) : nil, forKey: Self.shownEpisodeKey)
        }
        if defersLoad {
            itemSegments = []
            adMarks = []
        }
        listeningStatistics.begin(feedID: source.episodeID.feedID, position: self.position)
        let replay = !restoring && shouldPlay && (source.isPlayed || forceReplay)
        if replay {
            pendingReplayGeneration = generation
            engine.pause()
        } else {
            pendingReplayGeneration = nil
        }
        if !restoring {
            didReachEnd = false
            scheduleSelection(
                source.episodeID, replay: replay, generation: generation, startPosition: self.position,
                explicitStart: explicitStart ? self.position : nil,
                deferredReplaySource: replay ? source : nil
            )
        }
        // Only an item that is going to play is loading; one restored or queued while paused stays paused.
        state = shouldPlay ? .loading : .paused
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
        didRetryMegaphone = false
        cancelItemLoad()
        if defersLoad {
            engine.stop()
        } else if !replay {
            loadItem(source, identity: identity, position: self.position)
        }
        if !restoring { persist() }
    }

    func pausePlayback() {
        acceptAction()
        guard current != nil else {
            reject(.noCurrentEpisode)
            return
        }
        wasPlayingBeforeInterruption = false
        // Not listened to here yet, so a pause has nothing to save.
        guard !isLoadDeferred else { return }
        statisticsCheckpoint()
        listeningStatistics.flush()
        if state != .paused { pausedAt = now() }
        shouldAutoplay = false
        engine.pause()
        state = .paused
        if pendingReplayGeneration != nil || seekState.awaitingExplicitSelection
            || seekState.suppressTime || seekState.isResetPending || seekState.isUserPending {
            persist()
        } else {
            if let enginePosition = engine.currentPosition() { updatePosition(enginePosition) }
            persistCheckpoint(.pause)
        }
        publish()
    }

    func resumePlayback() {
        acceptAction()
        guard let current else {
            reject(.noCurrentEpisode)
            return
        }
        if pendingReplayGeneration != nil {
            shouldAutoplay = true
            state = .loading
            publish()
            return
        }
        if let sleepDeadline, now() >= sleepDeadline {
            expireSleepTimer()
            if advanceFromPausedEnd() { return }
        }
        if advanceFromPausedEnd() { return }
        if isLoadDeferred {
            start(source(for: current.episodeID) ?? current, position: position, shouldPlay: true,
                  capturePreviousPosition: false)
            return
        }
        wasPlayingBeforeInterruption = false
        let explicitSeek = seekState.consumeLocalResumePreference()
        let rewind = state == .paused && !explicitSeek
            && pausedAt.map { now().timeIntervalSince($0) >= 30 * 60 } == true
        if rewind, let identity {
            let target = max(0, position - 15)
            if target < position {
                listeningStatistics.suspendForSeek()
                let generation = seekState.beginResume()
                shouldAutoplay = true
                // One rewind per long pause; pausing before the seek lands starts a new one.
                pausedAt = nil
                if preparedIdentity != identity { state = .loading }
                seekEngine(to: target, identity: identity, generation: generation)
                publish()
                return
            }
        }
        let needsLocalCheckpoint = state == .paused
            && library.session.current == current.episodeID
            && library.episode(id: current.episodeID)?.progress != position
        pausedAt = nil
        shouldAutoplay = true
        if needsLocalCheckpoint {
            persistCheckpoint(.seek)
        } else {
            persist()
        }
        if preparedIdentity != identity, state == .paused {
            state = .loading
            publish()
        }
        engine.play(rate: rate)
    }

    @discardableResult
    private func advanceFromPausedEnd() -> Bool {
        guard state == .paused, didReachEnd, let current else { return false }
        acceptAction()
        reorderQueue()
        let completed = QueueRules.complete(current.episodeID, in: queue)
        guard let nextID = completed.current, nextID != current.episodeID,
              let next = source(for: nextID) else {
            stopPlayback(keepingPosition: true)
            return true
        }
        queue = completed
        start(next, position: next.isPlayed ? 0 : next.restoredPosition,
              shouldPlay: true, fromUpNext: true, capturePreviousPosition: false)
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
            if isCurrent(eventIdentity), seekState.pending == nil, !seekState.suppressTime,
               !seekState.awaitingExplicitSelection, pendingReplayGeneration == nil {
                listeningStatistics.observe(position: eventPosition, playing: state == .playing, rate: rate)
            }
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
            wasPlayingBeforeInterruption = state == .playing || state == .buffering
            if wasPlayingBeforeInterruption { pausedAt = now() }
            statisticsCheckpoint()
            listeningStatistics.flush()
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
        preparedIdentity = eventIdentity
        if let actualDuration = Self.validDuration(eventDuration) {
            observedDuration = actualDuration
            duration = actualDuration
            if let episodeID = current?.episodeID {
                registerPersistence(persistence.orderedTask { [library] in
                    try await library.recordMediaDuration(actualDuration, for: episodeID)
                })
            }
            updatePosition(position)
        }
        publish()
    }

    private func handleTransport(identity eventIdentity: PlaybackIdentity, isPlaying: Bool) {
        guard isCurrent(eventIdentity), state != .failed else { return }
        statisticsCheckpoint()
        if isPlaying {
            if state != .buffering { state = .playing }
        } else {
            if state == .playing || state == .buffering { pausedAt = now() }
            state = .paused
            shouldAutoplay = false
        }
        statisticsCheckpoint()
        if !isPlaying { listeningStatistics.flush() }
        publish()
    }

    private func handleBuffering(identity eventIdentity: PlaybackIdentity, isBuffering: Bool) {
        guard isCurrent(eventIdentity), state != .failed, shouldAutoplay else { return }
        if isBuffering {
            guard state != .buffering else { return }
            statisticsCheckpoint()
            state = .buffering
        } else if state == .buffering {
            statisticsCheckpoint()
            state = .playing
        } else {
            return
        }
        statisticsCheckpoint()
        publish()
    }

    private func handleFailure(identity eventIdentity: PlaybackIdentity, failure playbackFailure: PlaybackFailure) {
        guard isCurrent(eventIdentity) else { return }
        Logger.playback.error("failed: \(String(describing: playbackFailure), privacy: .private)")
        if itemSession != nil, let current {
            // Whatever happens next, the failed session isn't played again.
            megaphoneSessions[current.episodeID] = nil
            if !didRetryMegaphone {
                // The session has probably expired: find a new one and carry on from the same ad-free position.
                didRetryMegaphone = true
                Logger.playback.notice("megaphone session failed, resolving again")
                state = shouldAutoplay ? .loading : .paused
                publish()
                loadItem(current, identity: eventIdentity, position: position, freshSession: true)
                return
            }
        }
        statisticsCheckpoint()
        state = .failed
        statisticsCheckpoint()
        failure = playbackFailure
        shouldAutoplay = false
        persist()
        publish()
    }

    private func handleTime(identity eventIdentity: PlaybackIdentity, position eventPosition: TimeInterval) {
        guard isCurrent(eventIdentity), state == .playing || state == .buffering,
              !seekState.awaitingExplicitSelection, !seekState.isUserPending,
              !seekState.isResumePending, !seekState.suppressTime else { return }
        let changed = updatePosition(eventPosition)
        if changed { hasUnpersistedListeningSample = true }
        let shouldSave = changed && shouldPersistTimePosition()
        if shouldSave { persistCheckpoint(.periodic, periodic: true) }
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
        onCompanionClock?()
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
        guard isCurrent(eventIdentity),
              let intent = seekState.consumeCompletion(generation: eventSeekGeneration, succeeded: succeeded)
        else { return }
        listeningStatistics.observe(position: eventPosition, playing: state == .playing, rate: rate)
        switch intent {
        case let .listeningReset(resumeAfterSeek):
            if succeeded {
                updatePosition(eventPosition)
                publish()
                if resumeAfterSeek { engine.play(rate: rate) }
            } else {
                reject(.seekFailed)
            }
        case .resume:
            guard succeeded else {
                shouldAutoplay = false
                if state == .loading { state = .paused }
                reject(.seekFailed)
                return
            }
            updatePosition(eventPosition)
            if let sleepChapterEnd, sleepEndIdentity == eventIdentity, position >= sleepChapterEnd {
                expireSleepTimer()
                return
            }
            persistCheckpoint(.seek)
            publish()
            if shouldAutoplay { engine.play(rate: rate) }
        case .user:
            if succeeded {
                if eventPosition < (observedDuration ?? duration ?? .infinity) - 1 {
                    didReachEnd = false
                }
                updatePosition(eventPosition)
                if let sleepChapterEnd, sleepEndIdentity == eventIdentity, position >= sleepChapterEnd {
                    expireSleepTimer()
                    return
                }
                acceptAction()
                persistCheckpoint(.seek)
                publish()
            } else {
                reject(.seekFailed)
            }
        }
    }

    private func handleEnd(identity eventIdentity: PlaybackIdentity, position eventPosition: TimeInterval?) {
        guard isCurrent(eventIdentity), !seekState.awaitingExplicitSelection,
              !seekState.suppressTime, !seekState.isResetPending,
              let current else { return }
        statisticsCheckpoint(position: eventPosition)
        listeningStatistics.flush()
        if let actualEnd = eventPosition.flatMap(Self.validDuration) {
            observedDuration = actualEnd
            duration = actualEnd
        }
        updatePosition(eventPosition ?? duration ?? position)
        didReachEnd = true
        persistCheckpoint(.ended)
        if sleepEndIdentity == eventIdentity {
            expireSleepTimer()
            return
        }
        reorderQueue()
        let completed = QueueRules.complete(current.episodeID, in: queue)
        guard let nextID = completed.current, nextID != current.episodeID, let next = source(for: nextID) else {
            stopPlayback(keepingPosition: true)
            return
        }
        queue = completed
        start(next, position: next.isPlayed ? 0 : next.restoredPosition,
              shouldPlay: true, fromUpNext: true, capturePreviousPosition: false)
    }

    /// The completion is already committed, so no end checkpoint is written; a paused player stays paused.
    private func completeMarkedPlayed(_ episodeID: EpisodeID) {
        let wasPlaying = state == .playing || state == .buffering || shouldAutoplay
        reorderQueue()
        let completed = QueueRules.complete(episodeID, in: queue)
        guard let nextID = completed.current, nextID != episodeID, let next = source(for: nextID) else {
            stopPlayback(keepingPosition: true)
            return
        }
        queue = completed
        start(next, position: next.isPlayed ? 0 : next.restoredPosition,
              shouldPlay: wasPlaying, fromUpNext: true, capturePreviousPosition: false,
              defersLoad: isLoadDeferred && !wasPlaying)
    }

    /// Stops like the end of Up Next.
    private func stopPlayback(keepingPosition: Bool = false) {
        statisticsCheckpoint()
        listeningStatistics.flush()
        itemGeneration &+= 1
        seekState.invalidate()
        queue = QueueState()
        sampledPositions.removeAll()
        selection = nil
        pendingReplayGeneration = nil
        current = nil
        observedDuration = nil
        duration = nil
        isLoadDeferred = false
        defaults.removeObject(forKey: Self.shownEpisodeKey)
        if !keepingPosition { position = 0 }
        state = .idle
        failure = nil
        pausedAt = nil
        shouldAutoplay = false
        sleepDeadline = nil
        sleepChapterEnd = nil
        sleepEndIdentity = nil
        sleepInitialRemaining = nil
        sleepTask?.cancel()
        sleepTask = nil
        clockRevision &+= 1
        cancelItemLoad()
        engine.stop()
        scheduleSelection(nil, replay: false, generation: itemGeneration)
        persist()
        publish()
    }

    @discardableResult
    private func updatePosition(_ candidate: TimeInterval) -> Bool {
        let normalized = ProgressRules.clampedPosition(candidate, duration: observedDuration)
        guard normalized != position else { return false }
        position = normalized
        clockRevision &+= 1
        return true
    }

    private func shouldPersistTimePosition() -> Bool {
        guard !persistence.isPeriodicSavePending else { return false }
        guard let lastPositionSave = persistence.lastPositionSave else { return true }
        return now().timeIntervalSince(lastPositionSave) >= 60
    }

    private func expireSleepTimer() {
        sleepDeadline = nil
        sleepChapterEnd = nil
        sleepEndIdentity = nil
        sleepInitialRemaining = nil
        sleepTask?.cancel()
        sleepTask = nil
        shouldAutoplay = false
        statisticsCheckpoint()
        listeningStatistics.flush()
        if !isLoadDeferred, let enginePosition = engine.currentPosition(), updatePosition(enginePosition) {
            hasUnpersistedListeningSample = true
        }
        engine.pause()
        if current != nil {
            pausedAt = now()
            state = .paused
        }
        if didReachEnd || !hasUnpersistedListeningSample {
            persist()
        } else {
            persistCheckpoint(.pause)
        }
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
        Logger.playback.error("rejected: \(String(describing: error), privacy: .private)")
        errorRevision &+= 1
        actionError = error
        publish()
    }

    private func handleListeningChange(_ change: EpisodeListeningChange) {
        // Played, finished or newly listened episodes change what a group admits, so Up Next follows the plan
        // again. Progress checkpoints never do.
        defer {
            if change.origin != .checkpoint {
                reorderQueue()
                queueOrdering?.listeningChanged()
            }
        }
        switch change.origin {
        case .checkpoint:
            // Only this iPhone's own playback writes checkpoints, so the persisted unplayed → played edge counts
            // each finished pass once; marking played, sync and the Watch arrive with other origins.
            if !change.oldState.isPlayed, change.newState.isPlayed {
                listeningStatistics.recordCompletion(feedID: change.episodeID.feedID)
            }
        case .localExplicit, .remote, .companion: sampledPositions.removeValue(forKey: change.episodeID)
        }
        // Up Next drops an episode that just finished, here or on another device. One that was already played
        // stays: a finished episode scrubbed back and then interrupted is queued on purpose.
        let becamePlayed = change.newState.isPlayed
            && (!change.oldState.isPlayed || change.newState.passID != change.oldState.passID)
        if becamePlayed, queue.upcoming.contains(change.episodeID) {
            queue = QueueRules.remove(change.episodeID, from: queue)
            sampledPositions.removeValue(forKey: change.episodeID)
            persist()
            publish()
        }
        guard current?.episodeID == change.episodeID else { return }
        if case .checkpoint = change.origin { return }
        // Marking the current episode played here completes it like an actual end: the queue moves on.
        // One that is only shown moves on as well when it is finished elsewhere: Play would start it over, everywhere.
        if change.origin == .localExplicit || isLoadDeferred, change.newState.isPlayed, !change.oldState.isPlayed {
            // Finished elsewhere: the shared session changed then, not now.
            if change.origin != .localExplicit { carryOverDate = change.newState.updatedAt }
            completeMarkedPlayed(change.episodeID)
            return
        }
        if let previousSelection = selection {
            let sessionRevision = library.session.sessionRevision
            selection = Task {
                guard let selected = try await previousSelection.value else { return nil }
                let token = PlaybackSessionToken(
                    episodeID: change.episodeID,
                    sessionRevision: max(sessionRevision, selected.token.sessionRevision),
                    controlRevision: change.newControlRevision,
                    passID: change.newState.passID
                )
                return PlaybackSelection(token: token, position: change.newState.position, didReachEnd: false)
            }
        }
        let changedPass = change.newState.passID != change.oldState.passID
        let remotePausedCursorChanged = change.origin == .companion && state == .paused
            && change.newState.position != change.oldState.position
        guard pendingReplayGeneration != itemGeneration,
              changedPass || remotePausedCursorChanged else { return }
        resetCursor(to: change.newState.position, resuming: state == .playing || state == .buffering)
    }

    /// Moves the current episode to where it was listened to elsewhere, which isn't listening here.
    private func resetCursor(to requested: TimeInterval, resuming: Bool) {
        didReachEnd = false
        statisticsCheckpoint()
        listeningStatistics.suspendForSeek()
        if !isLoadDeferred { engine.pause() }
        shouldAutoplay = resuming
        state = .paused
        let target = ProgressRules.clampedPosition(requested, duration: observedDuration)
        position = target
        clockRevision &+= 1
        publish()
        guard let identity else { return }
        let generation = seekState.beginListeningReset(resumeAfterSeek: resuming)
        seekEngine(to: target, identity: identity, generation: generation)
    }

    private func statisticsCheckpoint(position: TimeInterval? = nil) {
        guard current != nil else { return }
        listeningStatistics.observe(
            position: position ?? engine.currentPosition() ?? self.position,
            playing: state == .playing,
            rate: rate
        )
    }

    private var metadata: PlaybackSessionMetadata {
        PlaybackSessionMetadata(
            queue: queue.upcoming,
            rate: rate,
            sleepDeadline: sleepDeadline,
            sleepEndEpisode: sleepChapterEnd == nil ? sleepEndIdentity?.episodeID : nil,
            pausedAt: pausedAt
        )
    }

    private func scheduleSelection(
        _ episodeID: EpisodeID?, replay: Bool, generation: UInt64,
        startPosition: TimeInterval? = nil,
        explicitStart: TimeInterval? = nil,
        deferredReplaySource: PlaybackSource? = nil
    ) {
        let selectedMetadata = metadata
        let selectedDuration = duration
        let task: Task<PlaybackSelection?, Error> = persistence.orderedTask { [library, now] in
            do {
                if replay, let episodeID {
                    _ = try await library.beginListeningPass(episodeID, at: now())
                }
                let selected = try await library.selectPlaybackEpisode(episodeID, position: startPosition)
                var result = selected
                if let explicitStart, let selected {
                    try await library.enqueuePlaybackCheckpoint(
                        PlaybackCheckpoint(
                            token: selected.token,
                            position: explicitStart,
                            mediaDuration: selectedDuration,
                            occurredAt: now(),
                            reason: .seek
                        ),
                        metadata: selectedMetadata
                    ).value
                    result = PlaybackSelection(token: selected.token, position: explicitStart, didReachEnd: false)
                }
                if self.itemGeneration == generation, let result {
                    self.seekState.completeExplicitSelection()
                    if result.didReachEnd { self.didReachEnd = true }
                    if let deferredReplaySource, let identity = self.identity {
                        self.pendingReplayGeneration = nil
                        self.loadItem(deferredReplaySource, identity: identity, position: result.position)
                    }
                }
                return result
            } catch {
                if self.itemGeneration == generation { self.seekState.completeExplicitSelection() }
                if self.itemGeneration == generation, replay {
                    self.pendingReplayGeneration = nil
                    self.shouldAutoplay = false
                    self.state = .failed
                    self.publish()
                }
                throw error
            }
        }
        selection = task
        registerPersistence(Task { _ = try await task.value })
    }

    private func persist() {
        let metadata = metadata
        registerPersistence(persistence.orderedTask { [library] in
            try await library.enqueuePlaybackMetadata(metadata).value
        })
    }

    private func persistCheckpoint(_ reason: PlaybackCheckpointReason, periodic: Bool = false) {
        guard current != nil, let selection else {
            persist()
            return
        }
        hasUnpersistedListeningSample = false
        let metadata = metadata
        let sample = position
        let mediaDuration = observedDuration
        let occurredAt = now()
        registerPersistence(persistence.orderedTask { [library] in
            guard let selected = try await selection.value else { return }
            try await library.enqueuePlaybackCheckpoint(
                PlaybackCheckpoint(
                    token: selected.token,
                    position: sample,
                    mediaDuration: mediaDuration,
                    occurredAt: occurredAt,
                    reason: reason
                ),
                metadata: metadata
            ).value
        }, periodic: periodic, checkpoint: true)
    }

    private func registerPersistence(
        _ task: Task<Void, Error>,
        periodic: Bool = false,
        checkpoint: Bool = false
    ) {
        let savedIdentity = identity
        let savedRevision = errorRevision
        persistence.register(task, periodic: periodic, checkpoint: checkpoint, now: now) { [weak self] in
            guard let self, self.identity == savedIdentity, self.errorRevision == savedRevision else { return }
            self.actionError = .persistenceFailed
            self.publish()
        }
    }

    func flushPersistence() async throws {
        try await persistence.flush()
    }

    private func publish() {
        let prepared = current.flatMap { source in
            identity.map {
                PlayerPreparedInput(
                    identity: $0,
                    title: source.title,
                    podcastTitle: source.podcastTitle,
                    author: source.author,
                    publicationDate: source.publicationDate,
                    duration: source.duration,
                    artworkURL: source.artworkURL,
                    chapters: source.chapters,
                    adMarks: adMarks
                )
            }
        }
        let playback = PlaybackProjection(
            identity: identity,
            state: state,
            duration: duration,
            rate: rate,
            failure: failure,
            isSeeking: (seekState.isUserPending && state == .playing)
                || (seekState.isResumePending && shouldAutoplay)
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
        widgetBridge?.accept(projection)
        updateMediaCachePlan()
    }

    /// Streams the playing episode in full and the next Up Next episodes ahead of time; downloads need neither.
    private func updateMediaCachePlan() {
        guard let mediaCache else { return }
        // A Megaphone enclosure has a session of its own per play; caching its bytes under the enclosure's URL
        // would be another session's layout, and a mapped session streams around the cache.
        let streamed = current.map(\.mediaURL).flatMap { $0.isFileURL || MegaphoneResolver.mightBeMegaphone($0) ? nil : $0 }
        let upcoming = queue.upcoming.lazy
            .filter { self.downloads?.localURL(for: $0) == nil }
            .compactMap { self.library.episode(id: $0)?.enclosureURL }
            .filter { !MegaphoneResolver.mightBeMegaphone($0) }
            .prefix(MediaCache.preloadedEpisodeCount)
        mediaCache.updatePlan(
            current: streamed,
            upcoming: Array(upcoming),
            isPlaying: state == .loading || state == .buffering || state == .playing
        )
    }

    private func queueRows() -> [QueueRowProjection] {
        guard queue.upcoming.count > 32 else {
            return queue.upcoming.compactMap { queueRow(for: $0) }
        }
        let podcasts = Dictionary(uniqueKeysWithValues: library.podcasts.map { ($0.feedID, $0) })
        return queue.upcoming.compactMap { episodeID in
            guard let episode = library.episode(id: episodeID) else { return nil }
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
        guard let episode = library.episode(id: episodeID) else { return nil }
        let podcast = library.storedPodcast(feedID: episodeID.feedID)
        return QueueRowProjection(
            episodeID: episodeID,
            title: episode.title,
            podcastTitle: podcast?.title ?? episode.author ?? "",
            artworkURL: episode.artworkURL ?? podcast?.artworkURL
        )
    }

    /// Hands the engine the item for `source`. A stream whose enclosure may be a Megaphone one is resolved to its
    /// session first (nothing plays meanwhile) and plays that session with its ad map; a download plays with the map
    /// saved beside it. Without a map the engine plays the enclosure as it always did. `freshSession` skips the
    /// sessions found earlier.
    private func loadItem(
        _ source: PlaybackSource, identity: PlaybackIdentity, position: TimeInterval, freshSession: Bool = false
    ) {
        cancelItemLoad()
        guard !source.mediaURL.isFileURL, MegaphoneResolver.mightBeMegaphone(source.mediaURL) else {
            handOver(source, session: nil, identity: identity, position: position)
            return
        }
        if !freshSession, let session = megaphoneSessions[source.episodeID] {
            handOver(source, session: session, identity: identity, position: position)
            return
        }
        // Silences what played before; seeks made until the session is found move pendingItemPosition.
        engine.stop()
        pendingItemPosition = position
        let resolve = resolveMegaphone
        itemLoad = Task { [weak self] in
            let session = await resolve(source.mediaURL)
            guard let self, !Task.isCancelled, self.identity == identity else { return }
            self.itemLoad = nil
            let start = self.pendingItemPosition ?? position
            self.pendingItemPosition = nil
            if let session {
                self.megaphoneSessions[source.episodeID] = session
            } else if freshSession {
                // The session that was playing failed and no new one can be found.
                self.handleFailure(identity: identity, failure: .unavailable)
                return
            }
            self.handOver(source, session: session, identity: identity, position: start)
        }
    }

    private func handOver(
        _ source: PlaybackSource, session: MegaphoneSession?, identity: PlaybackIdentity, position: TimeInterval
    ) {
        itemSession = session
        // Segments already known (this run's, or kept from an earlier one) go with the item; the rest follow when
        // they arrive, without restarting playback. An episode timed on a file gets none until the audio is known
        // to be that file.
        itemSegments = library.episode(id: source.episodeID).flatMap { episode in
            timelineCheck(of: episode, mediaURL: source.mediaURL).allowsTimedArtifacts
                ? segmentStore.cachedSegments(for: episode) : nil
        } ?? []
        adMarks = marks(for: itemSegments, episodeID: source.episodeID)
        let plan = sectionPlan(for: itemSegments, episodeID: source.episodeID)
        appliedSectionPlan = plan
        let item = session.map {
            PlaybackEngineItem(
                episodeID: source.episodeID, mediaURL: $0.sessionURL, adMap: $0.map,
                sections: plan.sections, insertedAdAction: plan.insertedAds, speedUpRate: plan.speedUpRate
            )
        } ?? PlaybackEngineItem(
            episodeID: source.episodeID,
            mediaURL: source.mediaURL,
            adMap: source.mediaURL.isFileURL ? downloads?.megaphoneMap(for: source.episodeID) : nil,
            sections: plan.sections,
            insertedAdAction: plan.insertedAds,
            speedUpRate: plan.speedUpRate
        )
        engine.replaceCurrentItem(with: item, identity: identity, position: position, rate: rate, shouldPlay: shouldAutoplay)
        loadSegments(for: source.episodeID, identity: identity)
        resolveStreamSize(for: source)
        reportTimelineMismatch(for: source)
    }

    /// Hands the observed length to `onTimelineMismatch` when the audio of an episode timed on a file isn't that
    /// file. A match, an unknown length and a timeline the app can't check report nothing.
    private func reportTimelineMismatch(for source: PlaybackSource) {
        guard let onTimelineMismatch, let expected = library.episode(id: source.episodeID)?.fileTimelineSize,
              expected > 0 else { return }
        let isDownload = source.mediaURL.isFileURL
        let observed = isDownload ? Self.fileLength(of: source.mediaURL) : streamSizes.bytes(of: source.mediaURL)
        guard let observed, observed != expected else { return }
        onTimelineMismatch(TimelineMismatch(
            episodeID: source.episodeID, size: observed, source: isDownload ? .download : .stream,
            url: isDownload ? nil : streamSizes.finalURL(of: source.mediaURL)
        ))
    }

    /// Whether the audio the engine plays for `episode` is the file its chapters, segments and transcript timings
    /// were made on: a download is measured on disk, a stream by what `resolveStreamSize` found. Episodes on the
    /// ad-free timeline always match.
    private func timelineCheck(of episode: StoredEpisode, mediaURL: URL) -> TimelineCheck {
        guard episode.fileTimelineSize != nil else { return .matches }
        let bytes = mediaURL.isFileURL ? Self.fileLength(of: mediaURL) : streamSizes.bytes(of: mediaURL)
        return episode.timelineCheck(audioBytes: bytes)
    }

    private static func fileLength(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    /// Finds the length of the stream an episode timed on a file plays, then lets its timed artifacts apply if it
    /// matches. Until it is known nothing timed applies; a probe that fails leaves it so until the next item.
    private func resolveStreamSize(for source: PlaybackSource) {
        guard !isLoadDeferred, !source.mediaURL.isFileURL, streamSizes.bytes(of: source.mediaURL) == nil,
              library.episode(id: source.episodeID)?.fileTimelineSize != nil, let identity else { return }
        let url = source.mediaURL
        streamSizeProbe?.cancel()
        streamSizeProbe = Task { [weak self, streamSizes] in
            guard await streamSizes.resolve(url) != nil, let self, !Task.isCancelled,
                  self.identity == identity else { return }
            self.timelineChanged(source.episodeID)
        }
    }

    /// The current episode's timeline or the length of its audio became known or changed: chapters and segments
    /// are applied or dropped to match.
    private func timelineChanged(_ episodeID: EpisodeID) {
        guard let current, current.episodeID == episodeID else { return }
        loadChapters(for: episodeID)
        if let identity { loadSegments(for: episodeID, identity: identity) }
        resolveStreamSize(for: current)
        reportTimelineMismatch(for: current)
    }

    /// Watches the current episode's record; a changed file timeline applies or drops its timed artifacts. Only the
    /// latest registration acts.
    private func observeTimeline(of episodeID: EpisodeID, requested: Int64?) {
        timelineObservation &+= 1
        let token = timelineObservation
        withObservationTracking {
            _ = library.episode(id: episodeID)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.timelineObservation == token, self.current?.episodeID == episodeID else { return }
                let size = self.library.episode(id: episodeID)?.fileTimelineSize
                if size == requested {
                    self.observeTimeline(of: episodeID, requested: requested)
                } else {
                    self.timelineChanged(episodeID)
                }
            }
        }
    }

    private func effectiveSectionSettings(episodeID: EpisodeID?) -> SectionPlaybackSettings {
        let guid = episodeID.flatMap { library.storedPodcast(feedID: $0.feedID)?.podcastGUID }
        return PodcastSectionOverride.effective(
            settings: sectionSettings, override: guid.flatMap { sectionOverrides[$0] }
        )
    }

    private func marks(for segments: [ListeningSegment], episodeID: EpisodeID?) -> [AdMark] {
        AdMark.make(segments, action: effectiveSectionSettings(episodeID: episodeID).promotions)
    }

    private func sectionPlan(for segments: [ListeningSegment], episodeID: EpisodeID?) -> PlaybackSectionPlan {
        let settings = effectiveSectionSettings(episodeID: episodeID)
        return PlaybackSectionPlan(
            sections: PlaybackSections.promotions(segments, settings: settings),
            insertedAds: settings.insertedAds,
            speedUpRate: settings.speedUpRate
        )
    }

    /// Fetches the episode's JSON chapters when the feed has none of its own, and shows them without restarting
    /// playback. Every path that sets or restores the current episode goes through `start`, which calls this; the
    /// observation below repeats it when a feed refresh gives the current episode a new chapters URL.
    private func loadChapters(for episodeID: EpisodeID) {
        chaptersLoad?.cancel()
        chaptersLoad = nil
        let episode = library.episode(id: episodeID)
        observeChaptersURL(of: episodeID, requested: episode?.chaptersURL)
        observeTimeline(of: episodeID, requested: episode?.fileTimelineSize)
        guard let episode, let source = current, source.episodeID == episodeID else { return }
        // Chapters timed on a file show only while the audio is known to be that file.
        let allowed = timelineCheck(of: episode, mediaURL: source.mediaURL).allowsTimedArtifacts
        let known = allowed
            ? ChaptersStore.effectiveChapters(of: episode, loaded: chaptersStore.cachedChapters(for: episode) ?? [])
            : []
        if source.chapters != known {
            current?.chapters = known
            publish()
        }
        guard allowed, !episode.hasFeedChapters, episode.chaptersURL != nil else { return }
        chaptersLoad = Task { [weak self, chaptersStore] in
            let loaded = await chaptersStore.chapters(for: episode)
            guard let self, !Task.isCancelled, !loaded.isEmpty, self.current?.episodeID == episodeID else { return }
            let chapters = ChaptersStore.effectiveChapters(of: episode, loaded: loaded)
            guard self.current?.chapters != chapters else { return }
            self.current?.chapters = chapters
            self.publish()
        }
    }

    /// Watches the current episode's record; a changed chapters URL loads its chapters. Only the latest
    /// registration acts, so switching episodes leaves no duplicate chains behind.
    private func observeChaptersURL(of episodeID: EpisodeID, requested: URL?) {
        chaptersObservation &+= 1
        let token = chaptersObservation
        withObservationTracking {
            _ = library.episode(id: episodeID)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.chaptersObservation == token, self.current?.episodeID == episodeID else { return }
                let url = self.library.episode(id: episodeID)?.chaptersURL
                if url == requested {
                    self.observeChaptersURL(of: episodeID, requested: requested)
                } else {
                    self.loadChapters(for: episodeID)
                }
            }
        }
    }

    /// Fetches the episode's segments when they aren't known yet, and hands the engine what changed. The
    /// observation repeats it when sync gives the current episode a new segments URL.
    private func loadSegments(for episodeID: EpisodeID, identity: PlaybackIdentity) {
        segmentsLoad?.cancel()
        segmentsLoad = nil
        let episode = library.episode(id: episodeID)
        observeSegmentsURL(of: episodeID, identity: identity, requested: episode?.segmentsURL)
        guard let episode, episode.segmentsURL != nil,
              current.map({ timelineCheck(of: episode, mediaURL: $0.mediaURL).allowsTimedArtifacts }) ?? true else {
            if !itemSegments.isEmpty, self.identity == identity {
                itemSegments = []
                applySectionPlan()
            }
            return
        }
        segmentsLoad = Task { [weak self, segmentStore] in
            let segments = await segmentStore.segments(for: episode)
            guard let self, !Task.isCancelled, self.identity == identity, self.itemSegments != segments else { return }
            self.itemSegments = segments
            self.applySectionPlan()
        }
    }

    /// Watches the current episode's record; a changed segments URL loads its segments. Only the latest
    /// registration acts.
    private func observeSegmentsURL(of episodeID: EpisodeID, identity: PlaybackIdentity, requested: URL?) {
        segmentsObservation &+= 1
        let token = segmentsObservation
        withObservationTracking {
            _ = library.episode(id: episodeID)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.segmentsObservation == token, self.identity == identity else { return }
                let url = self.library.episode(id: episodeID)?.segmentsURL
                if url == requested {
                    self.observeSegmentsURL(of: episodeID, identity: identity, requested: requested)
                } else {
                    self.loadSegments(for: episodeID, identity: identity)
                }
            }
        }
    }

    private func sectionSettingsMayHaveChanged() {
        let updated = SectionPlaybackSettings(defaults: defaults)
        let updatedOverrides = PodcastSectionOverride.overrides(in: defaults)
        guard updated != sectionSettings || updatedOverrides != sectionOverrides else { return }
        sectionSettings = updated
        sectionOverrides = updatedOverrides
        applySectionPlan()
    }

    private func applySectionPlan() {
        guard let identity else { return }
        let updated = marks(for: itemSegments, episodeID: identity.episodeID)
        if updated != adMarks {
            adMarks = updated
            publish()
        }
        let plan = sectionPlan(for: itemSegments, episodeID: identity.episodeID)
        guard plan != appliedSectionPlan else { return }
        appliedSectionPlan = plan
        engine.updateSections(plan, identity: identity)
    }

    private func cancelItemLoad() {
        itemLoad?.cancel()
        itemLoad = nil
        streamSizeProbe?.cancel()
        streamSizeProbe = nil
        pendingItemPosition = nil
        itemSession = nil
        segmentsLoad?.cancel()
        segmentsLoad = nil
    }

    /// While the item's session is still being found the engine has nothing to seek; the seek lands at once and the
    /// item starts there.
    private func seekEngine(to target: TimeInterval, identity: PlaybackIdentity, generation: UInt64) {
        guard pendingItemPosition != nil || isLoadDeferred else {
            engine.seek(to: target, identity: identity, seekGeneration: generation)
            return
        }
        if !isLoadDeferred { pendingItemPosition = target }
        receive(.seekCompleted(identity, seekGeneration: generation, position: target, succeeded: true))
    }

    private func source(for episodeID: EpisodeID) -> PlaybackSource? {
        guard let episode = library.episode(id: episodeID) else { return nil }
        let podcast = library.storedPodcast(feedID: episodeID.feedID)
        let mediaURL = downloads?.localURL(for: episodeID) ?? episode.enclosureURL
        let timed = timelineCheck(of: episode, mediaURL: mediaURL).allowsTimedArtifacts
        return PlaybackSource(
            episodeID: episodeID,
            title: episode.title,
            podcastTitle: podcast?.title ?? episode.author ?? "",
            author: episode.author,
            publicationDate: episode.publicationDate,
            artworkURL: episode.artworkURL ?? podcast?.artworkURL,
            mediaURL: mediaURL,
            duration: episode.duration,
            chapters: timed ? ChaptersStore.effectiveChapters(
                of: episode, loaded: chaptersStore.cachedChapters(for: episode) ?? []
            ) : [],
            restoredPosition: episode.progress,
            isPlayed: episode.isPlayed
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
    let author: String?
    let publicationDate: Date?
    let artworkURL: URL?
    let mediaURL: URL
    let duration: TimeInterval?
    var chapters: [Chapter]
    let restoredPosition: TimeInterval
    let isPlayed: Bool
}
