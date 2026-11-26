import Foundation
import os
import Observation
import FeedHouseCore

extension CompanionPlaybackState {
    /// Playing or about to: what the pause icon and the "Playing" accessibility value stand for.
    var isPlayingOrStarting: Bool {
        switch self {
        case .loading, .buffering, .playing: true
        case .idle, .paused, .failed: false
        }
    }
}

/// The only thing Watch views use for playback, as `PlayerProxy` is on the iPhone: one projection to draw and one
/// set of intents. The iPhone plays while it is reachable and the Watch isn't playing itself; otherwise the
/// Watch's own player does. Routing, the instant response to a tap and the fall back to the Watch live here, so
/// no view guesses which player to call or which command to send.
@MainActor @Observable
final class WatchPlaybackProxy {
    private let session: CompanionSession
    private let player: WatchPlayer
    private let library: LibraryStore

    /// Episode the listener just chose on the iPhone; drawn as loading until the iPhone answers.
    private var selecting: EpisodeID?
    /// What a tap shows until the iPhone's reply replaces it.
    private var pending: Pending?
    /// Crown volume for the iPhone: one step in flight, and only the latest level waits behind it.
    @ObservationIgnored private var volumeInFlight = false
    @ObservationIgnored private var queuedVolume: Double?
    /// The iPhone's route outlasting its reachability: from a link drop (or the app going inactive) while the
    /// iPhone was shown, until the link returns or `wakeGrace` after the app is active again.
    private var holdsPhoneRoute = false
    @ObservationIgnored private var holdRelease: Task<Void, Never>?
    @ObservationIgnored private var isAppActive = true
    @ObservationIgnored private var wasLinkReachable: Bool
    /// The listener moved playback to the Watch from Play On; a reachable iPhone no longer takes it over until
    /// they choose the iPhone again, and Play On keeps the iPhone row while WatchConnectivity reports it away
    /// (the app is inactive behind the audio route picker, for one). Lasts until relaunch, or until the iPhone
    /// starts playing after the Watch's last use (`phoneStartedPlaying`).
    private(set) var prefersWatch = false
    /// Applies the iPhone's newer copy of the shared session (`WatchCompanion`), awaiting any adoption under way.
    @ObservationIgnored var adoptPhoneSession: @MainActor () async -> Void = {}

    private struct Pending {
        var state: CompanionPlaybackState
        /// The position on screen when it was pinned; extrapolated forward from `at` while playing.
        var position: TimeInterval
        var at: Date
    }

    init(session: CompanionSession, player: WatchPlayer, library: LibraryStore) {
        self.session = session
        self.player = player
        self.library = library
        wasLinkReachable = session.isReachable
        observeLink()
    }

    // MARK: Routing

    var isReachable: Bool { session.isReachable }

    /// The iPhone is shown and commanded while it is reachable, unless the listener chose the Watch or the Watch
    /// itself is playing (it fell back after the iPhone refused or didn't answer), so nothing ever shows stale
    /// iPhone state or starts two players. A held route counts as reachable: see `applicationWillResignActive()`.
    /// So does a link that dropped a moment ago and whose hold `linkChanged()` hasn't started yet.
    var isPhone: Bool {
        (session.isReachable || holdsPhoneRoute || wasLinkReachable) && !prefersWatch
            && !(player.isPlaying || player.isLoading)
    }

    /// A Play On move is under way. It pauses one device and starts the other over several seconds (the Watch's
    /// output, the iPhone's answer, the stream), and a Play/Pause sent meanwhile went to whichever device the route
    /// pointed at then: it paused the iPhone under the move, which then failed, or resumed it after the move had
    /// paused it, so both played. Nothing else runs until the move ends; the player shows it loading.
    private(set) var isMoving = false

    /// A command to the iPhone is on its way, or a move; another one would be dropped or race it.
    var isBusy: Bool { isMoving || isPhone && (selecting != nil || pending != nil || session.isCommandPending) }

    /// Without the iPhone, the Watch is still starting an episode; starting it again would restart it.
    var isStartingOnWatch: Bool { !session.isReachable && player.isLoading }

    /// Why the iPhone refused or didn't answer the last command.
    var phoneError: String? { isPhone ? session.commandError : nil }

    // MARK: Projection

    var state: CompanionPlaybackState {
        if isMoving { return .loading }
        guard isPhone else {
            if player.isLoading { return .loading }
            if player.isPlaying { return .playing }
            return player.episodeID == nil ? .idle : .paused
        }
        if selecting != nil { return .loading }
        if let pending { return pending.state }
        guard let remote = session.remote else { return .idle }
        return remote.state ?? (remote.isPlaying ? .playing : .paused)
    }

    var episodeID: EpisodeID? { isPhone ? selecting ?? session.remote?.episodeID : player.episodeID }

    var title: String? {
        if isPhone, selecting == nil { return session.remote?.title }
        return episodeID.flatMap { library.episode(id: $0)?.title }
    }

    var artworkURL: URL? {
        if isPhone, selecting == nil { return session.remote?.artworkURL }
        guard let id = episodeID else { return nil }
        return library.episode(id: id)?.artworkURL ?? library.podcast(feedID: id.feedID)?.artworkURL
    }

    var duration: TimeInterval {
        guard isPhone else { return player.duration }
        if selecting != nil { return episodeID.flatMap { library.episode(id: $0)?.duration } ?? 0 }
        return session.remote?.duration ?? 0
    }

    var rate: Double { isPhone ? session.remote?.rate ?? 1 : player.rate }

    /// The output volume (0–1) of whichever device plays; nil from an iPhone build that doesn't report it.
    var volume: Double? { isPhone ? session.remote?.volume : player.volume }

    /// The playback position at `now`. The iPhone's is its last reported position advanced by wall-clock time
    /// while it plays (a snapshot without `capturedAt` stays as reported); the Watch's is read live from its
    /// engine. Only the readout leaf calls this, so only it redraws with the clock. Always On keeps extrapolating,
    /// as Apple's Always On guidance asks; if the iPhone paused meanwhile, its next snapshot corrects the ring in
    /// one step on wake (nothing animates).
    func position(at now: Date) -> TimeInterval {
        guard isPhone else { return player.livePosition }
        guard selecting == nil else { return 0 }
        let base = pending?.position ?? session.remote?.position ?? 0
        let stamp = pending?.at ?? session.remote?.capturedAt
        let advanced = state == .playing ? base + max(0, now.timeIntervalSince(stamp ?? now)) * rate : base
        return min(max(advanced, 0), duration > 0 ? duration : .infinity)
    }

    /// Up Next of whichever device plays.
    var upNext: [CompanionQueueItem] {
        guard !isPhone else { return session.remote?.queue ?? [] }
        return library.snapshot.queue.compactMap { id in
            library.episode(id: id).map {
                CompanionQueueItem(episodeID: id, title: $0.title,
                                   podcastTitle: library.podcast(feedID: id.feedID)?.title ?? "Podcast")
            }
        }
    }

    var upNextCount: Int { isPhone ? session.remote?.queue.count ?? 0 : library.snapshot.queue.count }

    // MARK: Intents

    /// One intent for the one button: pause while playing or starting, otherwise play (retry after a failure).
    /// Toward the iPhone the button changes at once, as it does on the iPhone, and the reply replaces it. When
    /// the iPhone refuses a play, the Watch plays instead; when its answer doesn't come, the iPhone may be
    /// playing, so the Watch doesn't. A failed pause is undone and the error stays visible.
    func togglePlayPause() async {
        guard !isMoving else { return }
        guard isPhone else { await player.toggle(); return }
        guard !isBusy else { return }
        let id = episodeID
        let now = Date()
        let wasPlayingOrStarting = state.isPlayingOrStarting
        pending = Pending(state: wasPlayingOrStarting ? .paused : .loading, position: position(at: now), at: now)
        let succeeded = await session.togglePlayPause()
        pending = nil
        // A command dropped because another was in flight leaves no error and changes nothing.
        guard !succeeded, session.commandError != nil, !session.commandOutcomeUnknown, !wasPlayingOrStarting,
              let id else { return }
        session.clearCommandError()
        await player.play(id)
    }

    func skip(_ seconds: TimeInterval) async {
        guard !isMoving else { return }
        guard isPhone else { await player.skip(seconds); return }
        guard !isBusy else { return }
        // The skip shows at once from the position on screen; the iPhone's reply replaces it.
        let now = Date()
        let target = min(max(position(at: now) + seconds, 0), duration > 0 ? duration : .infinity)
        pending = Pending(state: state, position: target, at: now)
        await session.skip(seconds)
        pending = nil
    }

    /// Plays an episode on whichever device plays. `present` shows the player: at once toward the iPhone, which
    /// draws the episode loading until it answers, and after a successful start on the Watch. Returns false when
    /// nothing started; the iPhone refusing falls back to the Watch, its answer not coming doesn't.
    @discardableResult
    func play(_ id: EpisodeID, present: @MainActor () -> Void) async -> Bool {
        guard !isMoving else { return false }
        guard isPhone else {
            await player.play(id)
            guard player.error == nil, player.issue == nil else { return false }
            present()
            return true
        }
        guard !isBusy else { return false }
        selecting = id
        present()
        let accepted = await session.select(id)
        selecting = nil
        if accepted { return true }
        guard session.commandError != nil, !session.commandOutcomeUnknown else { return false }
        session.clearCommandError()
        await player.play(id)
        return player.error == nil && player.issue == nil
    }

    func setRate(_ rate: Double) async {
        guard !isMoving else { return }
        if isPhone { await session.setRate(rate) } else { await player.setRate(rate) }
    }

    /// Sets the iPhone's volume from the Crown. Steps arrive faster than the iPhone answers, so they coalesce:
    /// intermediate levels are skipped, the last one always lands.
    func setPhoneVolume(_ level: Double) {
        guard isPhone else { return }
        queuedVolume = level
        guard !volumeInFlight else { return }
        volumeInFlight = true
        Task {
            while let next = queuedVolume {
                queuedVolume = nil
                await session.setVolume(next)
            }
            volumeInFlight = false
        }
    }

    // MARK: App activity and link flaps

    /// How long a held iPhone route lasts once the app is active and the link hasn't come back. A real Watch
    /// often reconnects several seconds after waking; an iPhone still away after this is treated as gone.
    static let wakeGrace: Duration = .seconds(10)

    /// WatchConnectivity reports the iPhone unreachable whenever this app isn't active (wrist down, the dimmed
    /// always-on screen), while waking, and after any exchange that timed out. Routing on that would draw the
    /// Watch's own player, often paused or on another episode, for a moment and then flip back. So whenever the
    /// iPhone was the route and the link drops, for any reason, the route holds: indefinitely while the app is
    /// inactive, and for `wakeGrace` once it is active. A link that returns ends the hold at once.
    ///
    /// Called from the application delegate, which runs before WatchConnectivity's reachability callback
    /// reaches the main actor.
    func applicationWillResignActive() {
        isAppActive = false
        holdRelease?.cancel()
        holdRelease = nil
        guard isPhone else { return }
        startHold(reason: "app inactive")
    }

    func applicationDidBecomeActive() {
        isAppActive = true
        guard holdsPhoneRoute else { return }
        if session.isReachable { endHold(reason: "link up on activation") } else { scheduleRelease() }
    }

    /// Re-registered after every change, as `WatchCompanion` does: the link is the only input to the hold.
    private func observeLink() {
        withObservationTracking {
            _ = session.isReachable
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.linkChanged()
                self?.observeLink()
            }
        }
    }

    private func linkChanged() {
        let reachable = session.isReachable
        let wasReachable = wasLinkReachable
        wasLinkReachable = reachable
        if reachable {
            if holdsPhoneRoute { endHold(reason: "link up") }
        } else if wasReachable, !prefersWatch, !(player.isPlaying || player.isLoading) {
            startHold(reason: "link down")
        }
    }

    private func startHold(reason: String) {
        guard !holdsPhoneRoute else {
            if isAppActive, holdRelease == nil, !session.isReachable { scheduleRelease() }
            return
        }
        holdsPhoneRoute = true
        Logger.companion.notice("iPhone route held: \(reason, privacy: .public)")
        if isAppActive, !session.isReachable { scheduleRelease() }
    }

    private func endHold(reason: String) {
        holdRelease?.cancel()
        holdRelease = nil
        guard holdsPhoneRoute else { return }
        holdsPhoneRoute = false
        Logger.companion.notice("iPhone route released: \(reason, privacy: .public)")
    }

    private func scheduleRelease() {
        holdRelease?.cancel()
        holdRelease = Task { [weak self] in
            try? await Task.sleep(for: Self.wakeGrace)
            guard !Task.isCancelled else { return }
            self?.holdRelease = nil
            self?.endHold(reason: "link still down \(Self.wakeGrace.components.seconds) s after activation")
        }
    }

    // MARK: Play On

    /// Play On lists the iPhone once it has reported, not only while WatchConnectivity calls it reachable: that
    /// flips whenever this app isn't active or an exchange went unanswered, and a row that comes and goes can't
    /// be relied on. Choosing it while it can't be reached says so.
    var showsPhoneRoute: Bool { session.remote != nil || session.isReachable || prefersWatch }

    /// Moves playback from the iPhone to the Watch. A playing iPhone keeps playing until the Watch has an audio
    /// output: on a real Watch that is Bluetooth headphones the system route picker connects, which can take
    /// seconds or never happen, and pausing first left nothing playing on either device. Once the output is up
    /// the iPhone pauses; the Watch then adopts the iPhone's session from the reply, so the iPhone's episode
    /// becomes current here with its Up Next, and plays it if the iPhone was playing. Nil on success; otherwise
    /// why, with the route unchanged.
    func moveToWatch() async -> String? {
        guard isPhone else { prefersWatch = true; return nil }
        guard !isBusy else { return "Wait for the iPhone to answer, then try again." }
        guard let id = session.remote?.episodeID else { prefersWatch = true; return nil }
        guard library.episode(id: id) != nil else { return "This episode isn't on the Watch yet." }
        let started = ContinuousClock.now
        let wasPlaying = state.isPlayingOrStarting
        isMoving = true
        defer { isMoving = false }
        Self.logMove("to the Watch: start (iPhone \(wasPlaying ? "playing" : "paused"))", since: started)
        if wasPlaying {
            guard await player.prepareOutput() else {
                Logger.companion.notice("move to the Watch: no audio output, the iPhone plays on")
                return "Connect Bluetooth headphones to play on Apple Watch. The iPhone keeps playing."
            }
            Self.logMove("to the Watch: audio output ready", since: started)
            guard await session.pause(), session.remote?.isPlaying != true else {
                Self.logMove("to the Watch: the iPhone didn't pause", since: started)
                // The output it took (Bluetooth headphones the iPhone was using) goes back.
                player.releaseOutput()
                return session.commandError ?? "The iPhone didn't pause."
            }
            Self.logMove("to the Watch: the iPhone paused", since: started)
        }
        await adoptPhoneSession()
        // An iPhone build without the shared session: its episode at the progress the Watch last heard.
        if player.episodeID != id { await player.adopt(id) }
        if wasPlaying, player.episodeID == id, let paused = session.remote?.position {
            // The reply reports where the iPhone paused; its pause checkpoint may not have reached the iPhone's
            // library, and so the session's listening state, yet. Saved here as a seek to that same position,
            // which can't pull the paused iPhone anywhere.
            await player.seek(to: paused)
        }
        prefersWatch = true
        if wasPlaying { await player.play(id) }
        Self.logMove("to the Watch: done", since: started)
        return nil
    }

    /// Returns playback to the iPhone. A playing Watch pauses first, so the two never play at once, and the
    /// iPhone takes its episode at that position; the iPhone answers only once its audio runs. If it refuses,
    /// the Watch plays on; if its answer doesn't come, it may be playing, so the Watch stays paused. A Watch
    /// start still waiting for an audio route is stopped, and a stream is dropped once the iPhone has it. Nil
    /// on success; otherwise why.
    func moveToPhone() async -> String? {
        guard session.canSend else { return "iPhone isn't in reach. Open FeedHouse on iPhone and try again." }
        guard !isMoving else { return "Wait for the move to finish, then try again." }
        isMoving = true
        defer { isMoving = false }
        let started = ContinuousClock.now
        Self.logMove("to the iPhone: start (Watch \(player.isPlaying ? "playing" : player.isLoading ? "loading" : "paused"))",
                     since: started)
        if player.isLoading { await player.pause() }
        guard let id = watchPlayingEpisode else {
            prefersWatch = false
            Self.logMove("to the iPhone: the Watch wasn't playing, nothing handed over", since: started)
            leaveToPhone()
            return nil
        }
        // Paused, with its checkpoint, before the iPhone starts: the iPhone's start stays the newer cursor. The
        // stream goes too, so the takeover doesn't wait behind it on the link.
        await player.pause()
        player.releaseStream()
        prefersWatch = false
        guard session.remote?.isPlaying != true else {
            player.finishHandoff()
            return nil
        }
        guard await session.takeOverIfIdle(id, at: player.livePosition),
              session.remote?.episodeID == id || session.remote?.isPlaying == true else {
            let error = session.commandError ?? "The iPhone didn't take over."
            Self.logMove("to the iPhone: not taken over (\(session.commandOutcomeUnknown ? "no answer" : "refused"))",
                         since: started)
            guard !session.commandOutcomeUnknown else {
                player.finishHandoff()
                return error
            }
            session.clearCommandError()
            prefersWatch = true
            await player.play(id)
            return error
        }
        player.finishHandoff()
        Self.logMove("to the iPhone: done", since: started)
        return nil
    }

    private static func logMove(_ step: String, since start: ContinuousClock.Instant) {
        Logger.companion.notice("move \(step, privacy: .public) at \(WatchPlayer.milliseconds(since: start)) ms")
    }

    // MARK: Handoff

    /// The episode the Watch itself is playing, which a reachable iPhone may take over.
    var watchPlayingEpisode: EpisodeID? { player.isPlaying ? player.episodeID : nil }

    /// The iPhone has reported and isn't playing, and the listener hasn't chosen the Watch.
    var phoneCanTakeOver: Bool { !prefersWatch && session.remote != nil && session.remote?.isPlaying != true }

    /// The Watch keeps playing until the iPhone accepts; it replies while still loading, so a reply that names
    /// this episode or reports playing is enough to stop the Watch. Meanwhile the Watch saves no progress, so
    /// nothing it sends later is newer than the iPhone's start (`WatchPlayer.beginHandoff`).
    func handOff(_ id: EpisodeID) async {
        player.beginHandoff()
        guard await session.takeOverIfIdle(id, at: player.livePosition),
              session.remote?.episodeID == id || session.remote?.isPlaying == true else {
            player.cancelHandoff()
            return
        }
        player.finishHandoff()
    }

    /// The iPhone started playing after the Watch last used the shared session (`WatchCompanion` calls this once
    /// the Watch has stopped, if it played): the device used last wins, so the iPhone is the route again, shown
    /// with its own play/pause state and commanded by the Watch's controls. Play On's choice of the Watch ends,
    /// which otherwise kept drawing the Watch's paused player under the iPhone's episode. The iPhone's snapshot
    /// can arrive as application context while the app is inactive and the link reads unreachable; the route
    /// then holds as it does through any link drop.
    func phoneStartedPlaying() {
        if prefersWatch {
            prefersWatch = false
            Logger.companion.notice("the iPhone started playing; the Watch is no longer the chosen route")
        }
        leaveToPhone()
        if !session.isReachable { startHold(reason: "the iPhone started playing") }
    }

    /// The iPhone is the route and the Watch isn't playing: its paused stream goes, and its audio output. AVPlayer
    /// keeps reading a paused stream ahead over the link WatchConnectivity shares; in a device run the iPhone's
    /// answer to Play sat behind one, the Watch marked the link failed and drew its own paused player for three
    /// minutes while the iPhone played.
    private func leaveToPhone() {
        player.releaseStream()
        player.releaseOutput()
    }
}
