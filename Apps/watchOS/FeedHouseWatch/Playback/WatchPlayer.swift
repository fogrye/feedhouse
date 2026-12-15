import AVFoundation
import Foundation
import MediaPlayer
import Observation
import OSLog
import FeedHouseCore

@MainActor @Observable
final class WatchPlayer {
    /// Recoverable blocks that get their own screen instead of the generic error alert.
    enum Issue: Equatable {
        case needsOutput(EpisodeID)
        case notOnWatch(EpisodeID)
    }

    private let library: LibraryStore
    private let downloads: DownloadService
    @ObservationIgnored private let engine = AVPlayer()
    @ObservationIgnored private var selection: PlaybackSelection?
    @ObservationIgnored private var periodicObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var volumeObserver: NSKeyValueObservation?
    @ObservationIgnored private var timeControlObserver: NSKeyValueObservation?
    @ObservationIgnored private var periodicCheckpointPending = false
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestedEpisodeID: EpisodeID?
    @ObservationIgnored private var hasReadyPosition = false
    /// Seek target requested before the item was ready; re-applied at `.readyToPlay` until a seek lands.
    @ObservationIgnored private var pendingSeek: TimeInterval?
    /// Megaphone: the ad layout of the installed item. While it is set the engine runs on the session file's
    /// timeline and everything this player reports, accepts or saves (position, duration, seeks, checkpoints,
    /// handoffs) is on the ad-free timeline; inserted ads get the Settings action (skip, speed up or play).
    @ObservationIgnored private var adMap: MegaphoneAdMap?
    /// What to do in inserted ads and promotions, read when an item is installed.
    @ObservationIgnored private var sectionSettings = SectionPlaybackSettings(defaults: .standard)
    /// A section to act on, on the engine's timeline.
    private struct WatchSection: Hashable {
        let range: Range<TimeInterval>
        let action: SectionAction
    }
    /// Every installed section with an action, inserted ads and promotions.
    @ObservationIgnored private var sections: [WatchSection] = []
    /// Boundary observers (start, and end for speed up) of the inserted ads, apart from those of the promotions
    /// and from `firstAudioObserver`.
    @ObservationIgnored private var adObservers: [Any] = []
    /// Boundary observers of the promotions, installed once their segments are loaded.
    @ObservationIgnored private var promotionObservers: [Any] = []
    @ObservationIgnored private var promotionsTask: Task<Void, Never>?
    @ObservationIgnored private let segments = WatchSegmentLoader()
    /// Sections playback is inside of at a sped-up rate.
    @ObservationIgnored private var activeSpeedUps: Set<WatchSection> = []
    /// The section the last seek landed in: playback didn't reach it naturally, so it is left alone.
    @ObservationIgnored private var respectedSection: WatchSection?
    /// The last stream session resolved, so resuming the same episode doesn't resolve again.
    @ObservationIgnored private var resolvedSession: (episodeID: EpisodeID, session: MegaphoneSession)?
    /// A mapped stream is re-resolved once per `play`; a second failure is reported.
    @ObservationIgnored private var hasRetriedMappedStream = false
    @ObservationIgnored private let megaphone = MegaphoneResolver()
    @ObservationIgnored private var lastCheckpointPosition: TimeInterval = 0
    @ObservationIgnored private var lastCheckpointAt = Date.distantPast
    /// What Now Playing was last told: the system extrapolates from it until the next update.
    @ObservationIgnored private var nowPlayingAnchor: (position: TimeInterval, at: Date, rate: Double)?
    /// The Watch has played this session itself, so it is the Now Playing app. Until then (a session shared from
    /// the iPhone, or after a handoff back) it publishes nothing: an idle local entry makes watchOS show the
    /// Watch's paused session instead of the iPhone's, and hide Now Playing altogether.
    @ObservationIgnored private var ownsNowPlaying = false
    /// The iPhone is taking this episode over. The Watch plays on until it confirms but records no progress: the
    /// iPhone saves its start, and a newer Watch cursor would pull the iPhone back when it lands there.
    @ObservationIgnored private var isHandingOff = false
    #if DEBUG
    @ObservationIgnored private var fixtureOutputChosen = false
    #endif
    private(set) var episodeID: EpisodeID?
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var issue: Issue?
    private(set) var rate: Double = 1
    private(set) var isStreaming = false
    /// The Watch's output volume (0–1), which the Crown changes while the player is focused.
    private(set) var volume = Double(AVAudioSession.sharedInstance().outputVolume)

    var activeEpisodeID: EpisodeID? { isPlaying || isLoading ? episodeID : nil }

    /// Where playback is now, read from the engine so a readout or a handoff is exact between the 5 s ticks that
    /// update `position`. It reads `position` first, always, so a reader is redrawn by what changes it: a seek or
    /// skip while paused moves no engine clock a paused readout would otherwise wait for.
    var livePosition: TimeInterval {
        let cached = position
        guard hasReadyPosition else { return cached }
        let seconds = engine.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? adFree(seconds) : cached
    }

    init(library: LibraryStore, downloads: DownloadService) {
        self.library = library
        self.downloads = downloads
        let saved = library.snapshot
        rate = CompanionPlaybackRate.isValid(saved.rate) ? saved.rate : 1
        engine.defaultRate = Float(rate)
        if let id = saved.current, let episode = library.episode(id: id) {
            episodeID = id
            position = saved.position
            duration = episode.duration ?? 0
            selection = PlaybackSelection(
                token: PlaybackSessionToken(episodeID: id, sessionRevision: saved.sessionRevision,
                                            controlRevision: episode.controlRevision, passID: episode.listening.passID),
                position: saved.position, didReachEnd: saved.didReachEnd
            )
            if let url = downloads.localURL(for: id) {
                install(url: url, map: downloads.megaphoneMap(for: id), at: position)
            }
        }
        periodicObserver = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 5, preferredTimescale: 600),
                                                          queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in self?.receiveTime(time) }
        }
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                   object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            // Never autoplay after an interruption; the user may have changed output.
            Task { @MainActor [weak self] in
                Self.log("audio interrupted")
                await self?.pause()
            }
        }
        routeObserver = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                Self.log("audio output gone")
                await self?.pause()
            }
        }
        // Waits and stalls between engine.play() and sound, for reading a device run: a stream slow to start shows
        // here, not in isPlaying.
        timeControlObserver = engine.observe(\.timeControlStatus, options: [.new]) { player, _ in
            let status = player.timeControlStatus
            let reason = player.reasonForWaitingToPlay?.rawValue
            Task { @MainActor in
                switch status {
                case .playing: Self.log("engine playing")
                case .paused: Self.log("engine paused")
                case .waitingToPlayAtSpecifiedRate: Self.log("engine waiting: \(reason ?? "unknown")")
                @unknown default: break
                }
            }
        }
        volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let level = change.newValue else { return }
            Task { @MainActor [weak self] in self?.volume = Double(level) }
        }
        configureRemoteCommands()
        updateNowPlaying()
    }

    isolated deinit {
        if let periodicObserver { engine.removeTimeObserver(periodicObserver) }
        for observer in adObservers + promotionObservers { engine.removeTimeObserver(observer) }
        promotionsTask?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        for (command, target) in commandTargets { command.removeTarget(target) }
    }

    func clearError() { error = nil }
    func clearIssue() { issue = nil }
    #if DEBUG
    func presentFixtureIssue(_ issue: Issue) { self.issue = issue }
    #endif

    func setRate(_ requested: Double) async {
        guard CompanionPlaybackRate.isValid(requested) else { return }
        rate = requested
        engine.defaultRate = Float(requested)
        if isPlaying { engine.rate = Float(effectiveRate) }
        do {
            try await library.enqueuePlaybackMetadata(metadata()).value
        } catch { self.error = error.localizedDescription }
        updateNowPlaying()
    }

    func play(_ id: EpisodeID) async {
        let started = ContinuousClock.now
        guard let episode = library.episode(id: id) else {
            rejectUnavailable(id, message: "Episode unavailable")
            return
        }
        let localURL = downloads.localURL(for: id)
        guard let url = localURL ?? streamURL(for: episode) else {
            rejectUnavailable(id, issue: .notOnWatch(id))
            return
        }
        if isLoading && (requestedEpisodeID == id || (requestedEpisodeID == nil && episodeID == id)) {
            return
        }
        if !isLoading, episodeID == id, canReuseCurrentItem(localURL: localURL), selection != nil, !episode.isPlayed,
           library.snapshot.didReachEnd == false {
            if !isPlaying { await resume() }
            return
        }
        Self.log("play: \(localURL == nil ? "stream" : "download")")
        generation &+= 1
        let currentGeneration = generation
        requestedEpisodeID = id
        isLoading = true
        error = nil
        await checkpoint(reason: .switchEpisode)
        guard currentGeneration == generation else { return Self.log("play superseded before audio") }
        // Streaming needs an active long-form session before the network item is created.
        do {
            try await configureAudio()
        } catch {
            guard currentGeneration == generation else { return }
            Self.log("play: no audio output after \(Self.milliseconds(since: started)) ms")
            rejectUnavailable(id, issue: .needsOutput(id))
            return
        }
        guard currentGeneration == generation else {
            return Self.log("play superseded while audio activated (\(Self.milliseconds(since: started)) ms)")
        }
        Self.log("play: audio active after \(Self.milliseconds(since: started)) ms")
        issue = nil
        engine.pause()
        selection = nil
        isPlaying = false
        // An enclosure that may be Megaphone is resolved to its session before the stream opens, and plays on the
        // ad-free timeline; a download's map sits next to its file. Unresolved plays the enclosure as it is.
        hasRetriedMappedStream = false
        var session: MegaphoneSession?
        if localURL == nil, MegaphoneResolver.mightBeMegaphone(url) {
            session = await mappedSession(for: id, enclosure: url)
            guard currentGeneration == generation else {
                return Self.log("play superseded while resolving (\(Self.milliseconds(since: started)) ms)")
            }
        }
        let map = localURL != nil ? downloads.megaphoneMap(for: id) : session?.map
        let playURL = localURL ?? session?.sessionURL ?? url
        let isSameEpisode = episodeID == id
        episodeID = id
        requestedEpisodeID = nil
        // The same episode reinstalls at the live position (a download replacing a stream, a failed item).
        let savedPosition = episode.isPlayed ? 0 : (isSameEpisode ? position : episode.progress)
        position = savedPosition
        duration = map?.adFreeDuration ?? episode.duration ?? 0
        isStreaming = localURL == nil
        install(url: playURL, map: map, at: savedPosition)
        do {
            if episode.isPlayed { _ = try await library.beginListeningPass(id, at: Date()) }
            selection = try await library.selectPlaybackEpisode(id)
            guard currentGeneration == generation else { return }
            let start = episode.isPlayed ? 0 : selection?.position ?? savedPosition
            position = start
            await seekEngine(to: start)
            guard currentGeneration == generation else { return Self.log("play superseded after seek") }
            engine.play()
            isPlaying = true
            isLoading = false
            ownsNowPlaying = true
            Self.log("play: started after \(Self.milliseconds(since: started)) ms")
            logFirstAudio(from: start, since: started)
            updateNowPlaying()
        } catch {
            guard currentGeneration == generation else { return }
            isLoading = false
            isPlaying = false
            self.error = error.localizedDescription
            Self.log("play failed: \(error.localizedDescription)")
            updateNowPlaying()
        }
    }

    @ObservationIgnored private var firstAudioObserver: Any?

    /// When the clock first moves past `start`: the moment the listener hears the episode, which for a stream comes
    /// seconds after `engine.play()`. Read from a device run.
    private func logFirstAudio(from start: TimeInterval, since started: ContinuousClock.Instant) {
        if let firstAudioObserver { engine.removeTimeObserver(firstAudioObserver) }
        let mark = CMTime(seconds: engineSeconds(adFree: start) + 0.5, preferredTimescale: 600)
        firstAudioObserver = engine.addBoundaryTimeObserver(forTimes: [NSValue(time: mark)], queue: .main) { [weak self] in
            Task { @MainActor [weak self] in
                Self.log("audio advancing after \(Self.milliseconds(since: started)) ms")
                guard let self, let observer = self.firstAudioObserver else { return }
                self.engine.removeTimeObserver(observer)
                self.firstAudioObserver = nil
            }
        }
    }

    /// Makes `id` the Watch's paused episode at its saved progress, without activating audio or saving progress:
    /// the shared session moved here from the iPhone, whose listening state already merged. The player shows it
    /// at once, also while the Watch then waits for headphones; Play or Choose Device starts it from there.
    func adopt(_ id: EpisodeID) async {
        guard !isPlaying, !isLoading, let episode = library.episode(id: id) else { return }
        guard episodeID != id || library.session.current != id else { return }
        Self.log("adopt the iPhone's episode")
        generation &+= 1
        let currentGeneration = generation
        requestedEpisodeID = nil
        issue = nil
        error = nil
        selection = nil
        episodeID = id
        let start = episode.isPlayed ? 0 : episode.progress
        position = start
        duration = episode.duration ?? 0
        let localURL = downloads.localURL(for: id)
        isStreaming = localURL == nil
        // A stream is created only once audio is active (`play`), so none is kept from the previous episode.
        if let localURL { install(url: localURL, map: downloads.megaphoneMap(for: id), at: start) } else { removeItem() }
        do {
            let selected = try await library.selectPlaybackEpisode(id)
            guard currentGeneration == generation else { return }
            selection = selected
        } catch {
            guard currentGeneration == generation else { return }
            self.error = error.localizedDescription
        }
        updateNowPlaying()
    }

    func toggle() async {
        if isPlaying || isLoading { await pause() }
        else if let episodeID { await play(episodeID) }
    }

    func pause() async {
        guard episodeID != nil || requestedEpisodeID != nil else { return }
        Self.log("pause (was \(isPlaying ? "playing" : isLoading ? "loading" : "paused"))")
        generation &+= 1
        requestedEpisodeID = nil
        engine.pause()
        isPlaying = false
        isLoading = false
        await checkpoint(reason: .pause)
        updateNowPlaying()
    }

    /// Starts a handoff to the iPhone: from now until `finishHandoff` or `cancelHandoff`, no checkpoint is saved.
    func beginHandoff() {
        Self.log("handoff to the iPhone: begin")
        isHandingOff = true
    }

    /// The iPhone refused or didn't answer, so the Watch keeps playing and recording progress.
    func cancelHandoff() {
        Self.log("handoff to the iPhone: cancelled")
        isHandingOff = false
    }

    /// The iPhone took over: stop without a checkpoint, leaving the iPhone's start as the newest cursor, and
    /// drop a stream (`releaseStream`).
    func finishHandoff() {
        Self.log("handoff to the iPhone: finished (was \(isPlaying ? "playing" : isLoading ? "loading" : "paused"))")
        generation &+= 1
        requestedEpisodeID = nil
        engine.pause()
        isPlaying = false
        isLoading = false
        isHandingOff = false
        ownsNowPlaying = false
        releaseStream()
        updateNowPlaying()
        releaseOutput()
    }

    /// Deactivates the Watch's audio session once nothing plays here, so an output it activated (Bluetooth
    /// headphones it took from the iPhone, for one) goes back and the Watch stops being the system's audio app.
    /// A failed Play On move and every handoff to the iPhone end here; playing again reactivates it.
    func releaseOutput() {
        guard !isPlaying, !isLoading else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            Self.log("audio output released")
        } catch {
            Self.log("audio output release failed: \(error.localizedDescription)")
        }
    }

    /// Drops a paused stream. AVPlayer reads a streamed episode far ahead (most of a 27-minute episode within
    /// seconds in the simulator, ignoring `preferredForwardBufferDuration`) and keeps reading while paused.
    /// Without Wi-Fi the Watch streams over the iPhone's Bluetooth link, which WatchConnectivity shares, so a
    /// command to the iPhone sent meanwhile is held up. Playing here again reopens the stream where it was.
    func releaseStream() {
        guard isStreaming, !isPlaying, !isLoading, engine.currentItem != nil else { return }
        Self.log("stream released")
        removeItem()
    }

    /// A failed item, a stream once a download exists, and a local item whose file is gone are not resumable.
    private func canReuseCurrentItem(localURL: URL?) -> Bool {
        guard let item = engine.currentItem, item.status != .failed else { return false }
        return isStreaming == (localURL == nil)
    }

    private func rejectUnavailable(_ id: EpisodeID, message: String? = nil, issue: Issue? = nil) {
        if requestedEpisodeID == id || (episodeID == id && isLoading) {
            generation &+= 1
            requestedEpisodeID = nil
            engine.pause()
            isPlaying = false
            isLoading = false
        }
        if let issue { self.issue = issue } else { error = message }
    }

    private func streamURL(for episode: StoredEpisode) -> URL? {
        #if DEBUG
        // AVPlayer bypasses URLProtocol, so fixtures stream a local copy of the fixture audio.
        if WatchFixtures.scenario != nil {
            guard !WatchFixtures.offline else { return nil }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("watch-fixture-stream-\(episode.id.guid).wav")
            if !FileManager.default.fileExists(atPath: url.path) {
                try? WatchFixtures.audio().write(to: url)
            }
            return url
        }
        #endif
        return episode.enclosureURL
    }

    func skip(_ seconds: TimeInterval) async {
        guard seconds.isFinite else { return }
        await seek(to: livePosition + seconds)
    }

    /// Saved as a seek, so the cursor can move back.
    func seek(to requested: TimeInterval) async {
        guard requested.isFinite, episodeID != nil, !isLoading else { return }
        let target = max(0, min(duration > 0 ? duration : .greatestFiniteMagnitude, requested))
        await seekEngine(to: target)
        position = target
        await checkpoint(reason: .seek)
        updateNowPlaying()
    }

    func checkpoint() async { await checkpoint(reason: .background) }
    func chooseAudioOutput() async {
        #if DEBUG
        fixtureOutputChosen = true
        #endif
        do {
            try await configureAudio()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Activates the Watch's audio output (the system route picker when it needs headphones) without playing or
    /// changing anything; false when no output came. Play On asks this before it stops the iPhone.
    func prepareOutput() async -> Bool {
        do {
            try await configureAudio()
            return true
        } catch {
            return false
        }
    }

    /// Choose Device on the headphones screen: pick a route, then retry the blocked episode.
    func chooseOutputAndPlay() async -> Bool {
        guard case .needsOutput(let id) = issue else { return false }
        #if DEBUG
        fixtureOutputChosen = true
        #endif
        do { try await configureAudio() } catch { return false }
        issue = nil
        await play(id)
        return issue == nil && error == nil
    }

    var outputName: String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName
    }

    func handleListeningChange(_ change: EpisodeListeningChange) {
        guard change.episodeID == episodeID, change.origin != .checkpoint else { return }
        let invalidated = selection.map {
            change.newControlRevision != $0.token.controlRevision
                || change.newState.passID != $0.token.passID
        } ?? false
        guard invalidated || (!isPlaying && !isLoading
                              && (change.newState.position != change.oldState.position
                                  || change.newState.isPlayed != change.oldState.isPlayed)) else { return }
        if invalidated {
            generation &+= 1
            engine.pause()
            isPlaying = false
            isLoading = false
            selection = nil
        }
        // Active remote progress is held by the database until the playback boundary. A paused
        // same-pass remote seek must instead replace the cached cursor, including backward seeks.
        guard !isPlaying && !isLoading else { return }
        position = change.newState.position
        hasReadyPosition = false
        pendingSeek = position
        noteSeek(toEngine: engineSeconds(adFree: position))
        if let item = engine.currentItem {
            engine.seek(to: CMTime(seconds: engineSeconds(adFree: position), preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] succeeded in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.engine.currentItem === item else { return }
                    self.hasReadyPosition = succeeded
                    if succeeded { self.pendingSeek = nil }
                }
            }
        }
        updateNowPlaying()
    }

    private func resume() async {
        guard let item = engine.currentItem, item.status != .failed else {
            if let episodeID { await play(episodeID) }
            return
        }
        let currentGeneration = generation
        let started = ContinuousClock.now
        Self.log("resume: \(isStreaming ? "stream" : "download")")
        isLoading = true
        if !hasReadyPosition {
            await seekEngine(to: position)
            guard generation == currentGeneration else { return }
        }
        do {
            try await configureAudio()
            guard generation == currentGeneration else {
                return Self.log("resume superseded while audio activated (\(Self.milliseconds(since: started)) ms)")
            }
            engine.play()
            isPlaying = true
            isLoading = false
            if !activeSpeedUps.isEmpty { applySectionRate() }
            error = nil
            issue = nil
            ownsNowPlaying = true
            Self.log("resume: started after \(Self.milliseconds(since: started)) ms")
            updateNowPlaying()
        } catch {
            guard generation == currentGeneration else { return }
            isLoading = false
            Self.log("resume: no audio output after \(Self.milliseconds(since: started)) ms")
            if let episodeID { issue = .needsOutput(episodeID) }
        }
    }

    private func install(url: URL, map: MegaphoneAdMap? = nil, at start: TimeInterval) {
        hasReadyPosition = false
        adMap = map
        sectionSettings = SectionPlaybackSettings(defaults: .standard)
        removeSections()
        let target = engineSeconds(adFree: start)
        pendingSeek = target > 0 ? start : nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver = nil
        let item = AVPlayerItem(url: url)
        engine.replaceCurrentItem(with: item)
        installSections(in: item)
        noteSeek(toEngine: target)
        loadPromotions(in: item)
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime,
                                                               object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor [weak self, weak item] in
                guard let self, let item, self.engine.currentItem === item else { return }
                await self.finish()
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.engine.currentItem === item else { return }
                if item.status == .failed {
                    Self.log("item failed: \(item.error?.localizedDescription ?? "unknown")")
                    if self.isStreaming, self.adMap != nil, !self.hasRetriedMappedStream,
                       await self.recoverMappedStream(failed: item) {
                        self.updateNowPlaying()
                        return
                    }
                    guard self.engine.currentItem === item else { return }
                    self.engine.pause()
                    self.isPlaying = false
                    self.isLoading = false
                    if self.isStreaming, let id = self.episodeID, Self.isOffline(item.error) {
                        self.issue = .notOnWatch(id)
                    } else {
                        self.error = item.error?.localizedDescription ?? "Unable to play this episode"
                    }
                    await self.checkpoint(reason: .pause)
                } else if item.status == .readyToPlay {
                    Self.log("item ready")
                    // A seek issued before the item was ready may have been dropped; land it before playback moves on.
                    if !self.hasReadyPosition, let target = self.pendingSeek {
                        await self.seekEngine(to: target)
                        guard self.engine.currentItem === item else { return }
                    }
                    let measured = item.duration.seconds
                    if measured.isFinite && measured > 0 {
                        let adFreeDuration = self.adFree(measured)
                        self.duration = adFreeDuration
                        if let id = self.episodeID { try? await self.library.recordMediaDuration(adFreeDuration, for: id) }
                    }
                }
                self.updateNowPlaying()
            }
        }
        if target > 0 {
            engine.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self, weak item] succeeded in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.engine.currentItem === item else { return }
                    self.hasReadyPosition = succeeded
                    if succeeded { self.pendingSeek = nil }
                }
            }
        } else {
            hasReadyPosition = true
        }
    }

    /// A mapped stream failed (a Megaphone session expires): resolves the enclosure again once and resumes on the
    /// new session at the same ad-free position. True when handled, false when the failure should be reported.
    private func recoverMappedStream(failed item: AVPlayerItem) async -> Bool {
        hasRetriedMappedStream = true
        guard let id = episodeID, let episode = library.episode(id: id), let enclosure = streamURL(for: episode) else {
            return false
        }
        let resumeAt = max(position, livePosition)
        let wasPlaying = isPlaying || isLoading
        let currentGeneration = generation
        resolvedSession = nil
        Self.log("mapped stream failed: resolving again")
        isPlaying = false
        isLoading = wasPlaying
        let fresh = await mappedSession(for: id, enclosure: enclosure)
        guard currentGeneration == generation, engine.currentItem === item else { return true }
        guard let fresh else { return false }
        position = resumeAt
        duration = fresh.map.adFreeDuration
        install(url: fresh.sessionURL, map: fresh.map, at: resumeAt)
        await seekEngine(to: resumeAt)
        guard currentGeneration == generation else { return true }
        if wasPlaying {
            engine.play()
            isPlaying = true
            isLoading = false
        }
        Self.log("mapped stream: resumed on a new session")
        return true
    }

    /// The session an enclosure currently redirects to, nil when it isn't Megaphone or can't be resolved in time
    /// (the caller then plays the enclosure itself, unmapped).
    private func mappedSession(for id: EpisodeID, enclosure: URL) async -> MegaphoneSession? {
        if let resolvedSession, resolvedSession.episodeID == id { return resolvedSession.session }
        let resolver = megaphone
        let session = await withTaskGroup(of: MegaphoneSession?.self) { group in
            group.addTask { await resolver.resolve(enclosure) }
            group.addTask {
                try? await Task.sleep(for: .seconds(10))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        resolvedSession = session.map { (id, $0) }
        return session
    }

    private func adFree(_ engineSeconds: TimeInterval) -> TimeInterval {
        adMap?.adFreeTime(session: engineSeconds) ?? engineSeconds
    }

    private func engineSeconds(adFree seconds: TimeInterval) -> TimeInterval {
        adMap?.sessionTime(adFree: seconds) ?? seconds
    }

    /// Inserted ads with an action get boundary observers at their start (an ad at 0 is left by the start seek).
    /// They belong to the engine, not the item, so each install replaces them.
    private func installSections(in item: AVPlayerItem) {
        guard let map = adMap, sectionSettings.insertedAds != .play else { return }
        let ads = map.insertedRanges.map { WatchSection(range: $0, action: sectionSettings.insertedAds) }
        sections += ads
        adObservers = observers(for: ads, in: item)
    }

    /// Promotions come from the episode's segments, which are fetched or read from the cache once per item.
    private func loadPromotions(in item: AVPlayerItem) {
        promotionsTask?.cancel()
        promotionsTask = nil
        guard sectionSettings.promotions != .play, let id = episodeID,
              let url = library.episode(id: id)?.segmentsURL else { return }
        let loader = segments
        promotionsTask = Task { [weak self, weak item] in
            let found = await loader.segments(for: id, url: url)
            guard !Task.isCancelled, let self, let item, self.engine.currentItem === item, self.episodeID == id else {
                return
            }
            self.installPromotions(found, in: item)
        }
    }

    private func installPromotions(_ found: [ListeningSegment], in item: AVPlayerItem) {
        let promotions = PlaybackSections.promotions(found, settings: sectionSettings).compactMap { section -> WatchSection? in
            let range = engineSeconds(adFree: section.range.lowerBound)..<engineSeconds(adFree: section.range.upperBound)
            return range.isEmpty ? nil : WatchSection(range: range, action: section.action)
        }
        guard !promotions.isEmpty else { return }
        sections += promotions
        promotionObservers = observers(for: promotions, in: item)
    }

    /// A boundary observer at each section's start, and at its end when it speeds up. Playback arriving there
    /// acts; nothing polls.
    private func observers(for list: [WatchSection], in item: AVPlayerItem) -> [Any] {
        var handles: [Any] = []
        for section in list {
            if section.range.lowerBound > 0 {
                let mark = CMTime(seconds: section.range.lowerBound, preferredTimescale: 600)
                handles.append(engine.addBoundaryTimeObserver(forTimes: [NSValue(time: mark)], queue: .main) {
                    [weak self, weak item] in
                    MainActor.assumeIsolated {
                        guard let self, let item, self.engine.currentItem === item else { return }
                        self.arrive(at: section)
                    }
                })
            }
            if section.action == .speedUp {
                let mark = CMTime(seconds: section.range.upperBound, preferredTimescale: 600)
                handles.append(engine.addBoundaryTimeObserver(forTimes: [NSValue(time: mark)], queue: .main) {
                    [weak self, weak item] in
                    MainActor.assumeIsolated {
                        guard let self, let item, self.engine.currentItem === item else { return }
                        if self.activeSpeedUps.remove(section) != nil { self.applySectionRate() }
                    }
                })
            }
        }
        return handles
    }

    private func removeSections() {
        for observer in adObservers + promotionObservers { engine.removeTimeObserver(observer) }
        adObservers = []
        promotionObservers = []
        promotionsTask?.cancel()
        promotionsTask = nil
        sections = []
        activeSpeedUps = []
        respectedSection = nil
    }

    /// A seek (the listener's, a remote one or the start position) is about to land at `seconds`: a section it
    /// lands in is left alone until playback leaves it, and a speed-up in progress ends.
    private func noteSeek(toEngine seconds: TimeInterval) {
        respectedSection = sections.first { $0.range.contains(seconds) }
        if !activeSpeedUps.isEmpty {
            activeSpeedUps = []
            applySectionRate()
        }
    }

    /// Playback reached the start of `section` by playing. A seek that crossed the mark and landed inside the
    /// section, or past it, doesn't act.
    private func arrive(at section: WatchSection) {
        let now = engine.currentTime().seconds
        guard now.isFinite, now >= section.range.lowerBound - 0.5, now < section.range.upperBound,
              respectedSection != section else { return }
        switch section.action {
        case .skip: skipSection(section)
        case .speedUp:
            activeSpeedUps.insert(section)
            applySectionRate()
        case .play: break
        }
    }

    /// Jumps to the end of `section` (and of skipped sections that follow it directly), or ends the episode when
    /// they are its last bytes. This is not a seek by the listener: nothing is saved as one.
    private func skipSection(_ section: WatchSection) {
        var end = section.range.upperBound
        while let next = sections.first(where: {
            $0.action == .skip && $0.range.lowerBound <= end + 0.05 && end < $0.range.upperBound
        }) {
            end = next.range.upperBound
        }
        if end >= engineDuration - 0.1 {
            guard isPlaying else { return }
            engine.pause()
            Task { await finish() }
            return
        }
        let before = activeSpeedUps.count
        activeSpeedUps = activeSpeedUps.filter { $0.range.contains(end) }
        if activeSpeedUps.count != before { applySectionRate() }
        engine.seek(to: CMTime(seconds: end, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// The end of the item on the engine's timeline.
    private var engineDuration: TimeInterval {
        if let map = adMap { return map.sessionDuration }
        let item = engine.currentItem?.duration.seconds
        if let item, item.isFinite, item > 0 { return item }
        return duration
    }

    /// The listener's rate, or the faster of it and the speed-up rate inside a section set to speed up.
    private var effectiveRate: Double {
        activeSpeedUps.isEmpty ? rate : max(rate, sectionSettings.speedUpRate)
    }

    private func applySectionRate() {
        if isPlaying { engine.rate = Float(effectiveRate) }
        updateNowPlaying()
    }

    private func removeItem() {
        removeSections()
        adMap = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        statusObserver = nil
        engine.replaceCurrentItem(with: nil)
        hasReadyPosition = false
        pendingSeek = nil
    }

    private func seekEngine(to seconds: TimeInterval) async {
        pendingSeek = seconds
        noteSeek(toEngine: engineSeconds(adFree: seconds))
        let completed = await engine.seek(to: CMTime(seconds: engineSeconds(adFree: seconds), preferredTimescale: 600),
                                          toleranceBefore: .zero, toleranceAfter: .zero)
        if completed {
            hasReadyPosition = true
            if pendingSeek == seconds { pendingSeek = nil }
        }
    }

    /// The periodic observer only drives checkpoints, so `position` is at most 5 s old while playing. Now
    /// Playing needs no tick: the system extrapolates elapsed time from the rate set at each state change, and is
    /// corrected only when the engine has drifted from that (a stalled stream that still counts as playing).
    private func receiveTime(_ time: CMTime) {
        guard isPlaying, time.seconds.isFinite, time.seconds >= 0 else { return }
        position = adFree(time.seconds)
        if let anchor = nowPlayingAnchor {
            let expected = anchor.position + Date().timeIntervalSince(anchor.at) * anchor.rate
            if abs(position - expected) > 2 { updateNowPlaying() }
        }
        if !periodicCheckpointPending, Date().timeIntervalSince(lastCheckpointAt) >= 15,
           abs(position - lastCheckpointPosition) >= 10 {
            periodicCheckpointPending = true
            Task {
                await checkpoint(reason: .periodic)
                periodicCheckpointPending = false
            }
        }
    }

    private func checkpoint(reason: PlaybackCheckpointReason) async {
        guard let selection, !isHandingOff else { return }
        let seconds = engine.currentTime().seconds
        if hasReadyPosition && seconds.isFinite && seconds >= 0 { position = adFree(seconds) }
        let checkpoint = PlaybackCheckpoint(token: selection.token, position: position,
                                            mediaDuration: duration > 0 ? duration : nil,
                                            occurredAt: Date(), reason: reason)
        do {
            try await library.enqueuePlaybackCheckpoint(checkpoint, metadata: metadata()).value
            lastCheckpointPosition = position
            lastCheckpointAt = Date()
        } catch { self.error = error.localizedDescription }
    }

    private func metadata() -> PlaybackSessionMetadata {
        PlaybackSessionMetadata(queue: library.snapshot.queue, rate: rate,
                                sleepDeadline: nil, sleepEndEpisode: nil,
                                pausedAt: isPlaying ? nil : Date())
    }

    private static func isOffline(_ error: Error?) -> Bool {
        let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                                           .internationalRoamingOff, .cannotConnectToHost, .timedOut,
                                           .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]
        var candidate = error as NSError?
        while let current = candidate {
            if current.domain == NSURLErrorDomain, offline.contains(URLError.Code(rawValue: current.code)) { return true }
            candidate = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Up Next continues on the Watch as it does on the iPhone: the next episode it holds starts.
    private func finish() async {
        guard let id = episodeID else { return }
        isPlaying = false
        position = duration
        await checkpoint(reason: .ended)
        updateNowPlaying()
        let next = QueueRules.complete(id, in: QueueState(current: id, upcoming: library.session.queue))
        guard let nextID = next.current, nextID != id else { return }
        do {
            try await library.setQueue(next.upcoming)
        } catch {
            self.error = error.localizedDescription
            return
        }
        await play(nextID)
    }

    private func configureAudio() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        #if DEBUG
        // Fixture simulators may have no eligible physical watch route. AVPlayer still plays
        // downloaded media; only the route activation dialog is bypassed.
        if WatchFixtures.scenario != nil {
            if WatchFixtures.noAudioRoute && !fixtureOutputChosen { throw WatchAudioActivationError.unavailable }
            return
        }
        #endif
        // The async form: a completion closure written here would inherit main-actor isolation, and
        // AVAudioSession calls it on its own queue, which traps.
        guard try await session.activate(options: []) else { throw WatchAudioActivationError.unavailable }
    }


    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commandTargets.append((commands.playCommand, commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                Self.log("remote command: play")
                if let self, let id = self.episodeID { await self.play(id) }
            }
            return .success
        }))
        commandTargets.append((commands.pauseCommand, commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                Self.log("remote command: pause")
                await self?.pause()
            }
            return .success
        }))
        commandTargets.append((commands.togglePlayPauseCommand, commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                Self.log("remote command: toggle")
                await self?.toggle()
            }
            return .success
        }))
        commandTargets.append((commands.skipForwardCommand, commands.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in await self?.skip(30) }
            return .success
        }))
        commandTargets.append((commands.skipBackwardCommand, commands.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in await self?.skip(-15) }
            return .success
        }))
        commands.skipForwardCommand.preferredIntervals = [30]
        commands.skipBackwardCommand.preferredIntervals = [15]
    }

    private func updateNowPlaying() {
        for (command, _) in commandTargets where command.isEnabled != ownsNowPlaying {
            command.isEnabled = ownsNowPlaying
        }
        guard ownsNowPlaying, let episodeID, let episode = library.episode(id: episodeID) else {
            nowPlayingAnchor = nil
            if MPNowPlayingInfoCenter.default().nowPlayingInfo != nil {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
            return
        }
        let elapsed = livePosition
        let playbackRate = isPlaying ? effectiveRate : 0
        nowPlayingAnchor = (elapsed, Date(), playbackRate)
        var info: [String: Any] = [MPMediaItemPropertyTitle: episode.title,
                                    MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
                                    MPNowPlayingInfoPropertyPlaybackRate: playbackRate,
                                    MPNowPlayingInfoPropertyDefaultPlaybackRate: rate]
        if let title = library.podcast(feedID: episodeID.feedID)?.title {
            info[MPMediaItemPropertyAlbumTitle] = title
        }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// One unified-log line per state change, for reading a device run (category `playback`, public: no
    /// identifiers or URLs are passed in).
    static func log(_ message: String) {
        Logger.playback.notice("watch player: \(message, privacy: .public)")
    }

    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        Int((ContinuousClock.now - start) / .milliseconds(1))
    }
}

private enum WatchAudioActivationError: LocalizedError {
    case unavailable
    var errorDescription: String? { "No audio output is available" }
}
