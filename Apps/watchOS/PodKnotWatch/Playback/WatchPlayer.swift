import AVFoundation
import Foundation
import MediaPlayer
import Observation
import PodKnotCore

@MainActor @Observable
final class WatchPlayer {
    private let library: LibraryStore
    private let downloads: DownloadService
    @ObservationIgnored private let engine = AVPlayer()
    @ObservationIgnored private var selection: PlaybackSelection?
    @ObservationIgnored private var periodicObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var periodicCheckpointPending = false
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestedEpisodeID: EpisodeID?
    @ObservationIgnored private var hasReadyPosition = false
    @ObservationIgnored private var lastCheckpointPosition: TimeInterval = 0
    @ObservationIgnored private var lastCheckpointAt = Date.distantPast
    private(set) var episodeID: EpisodeID?
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var error: String?

    var activeEpisodeID: EpisodeID? { isPlaying || isLoading ? episodeID : nil }

    init(library: LibraryStore, downloads: DownloadService) {
        self.library = library
        self.downloads = downloads
        let saved = library.snapshot
        if let id = saved.current, let episode = library.episode(id: id) {
            episodeID = id
            position = saved.position
            duration = episode.duration ?? 0
            selection = PlaybackSelection(
                token: PlaybackSessionToken(episodeID: id, sessionRevision: saved.sessionRevision,
                                            controlRevision: episode.controlRevision, passID: episode.listening.passID),
                position: saved.position, didReachEnd: saved.didReachEnd
            )
            if let url = downloads.localURL(for: id) { install(url: url, at: position) }
        }
        periodicObserver = engine.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                          queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in self?.receiveTime(time) }
        }
        let center = NotificationCenter.default
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification,
                                                   object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            // Never autoplay after an interruption; the user may have changed output.
            Task { @MainActor [weak self] in await self?.pause() }
        }
        routeObserver = center.addObserver(forName: AVAudioSession.routeChangeNotification,
                                            object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in await self?.pause() }
        }
        configureRemoteCommands()
        updateNowPlaying()
    }

    isolated deinit {
        if let periodicObserver { engine.removeTimeObserver(periodicObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        for (command, target) in commandTargets { command.removeTarget(target) }
    }

    func clearError() { error = nil }

    func play(_ id: EpisodeID) async {
        guard let episode = library.episode(id: id) else {
            rejectUnavailable(id, message: "Episode unavailable")
            return
        }
        guard let url = downloads.localURL(for: id) else {
            rejectUnavailable(id, message: "Download this episode to play it on your watch")
            return
        }
        if isLoading && (requestedEpisodeID == id || (requestedEpisodeID == nil && episodeID == id)) {
            return
        }
        if !isLoading, episodeID == id, engine.currentItem != nil, selection != nil, !episode.isPlayed,
           library.snapshot.didReachEnd == false {
            if !isPlaying { await resume() }
            return
        }
        generation &+= 1
        let currentGeneration = generation
        requestedEpisodeID = id
        isLoading = true
        error = nil
        await checkpoint(reason: .switchEpisode)
        guard currentGeneration == generation else { return }
        engine.pause()
        selection = nil
        isPlaying = false
        episodeID = id
        requestedEpisodeID = nil
        let savedPosition = episode.isPlayed ? 0 : episode.progress
        position = savedPosition
        duration = episode.duration ?? 0
        install(url: url, at: savedPosition)
        do {
            if episode.isPlayed { _ = try await library.beginListeningPass(id, at: Date()) }
            selection = try await library.selectPlaybackEpisode(id)
            guard currentGeneration == generation else { return }
            let start = episode.isPlayed ? 0 : selection?.position ?? savedPosition
            position = start
            await seekEngine(to: start)
            guard currentGeneration == generation else { return }
            try await configureAudio()
            guard currentGeneration == generation else { return }
            engine.play()
            isPlaying = true
            isLoading = false
            updateNowPlaying()
        } catch {
            guard currentGeneration == generation else { return }
            isLoading = false
            isPlaying = false
            self.error = error.localizedDescription
            updateNowPlaying()
        }
    }

    func toggle() async {
        if isPlaying || isLoading { await pause() }
        else if let episodeID { await play(episodeID) }
    }

    func pause() async {
        guard episodeID != nil || requestedEpisodeID != nil else { return }
        generation &+= 1
        requestedEpisodeID = nil
        engine.pause()
        isPlaying = false
        isLoading = false
        await checkpoint(reason: .pause)
        updateNowPlaying()
    }
    private func rejectUnavailable(_ id: EpisodeID, message: String) {
        if requestedEpisodeID == id || (episodeID == id && isLoading) {
            generation &+= 1
            requestedEpisodeID = nil
            engine.pause()
            isPlaying = false
            isLoading = false
        }
        error = message
    }

    func skip(_ seconds: TimeInterval) async {
        guard seconds.isFinite, episodeID != nil, !isLoading else { return }
        let target = max(0, min(duration > 0 ? duration : .greatestFiniteMagnitude, position + seconds))
        await seekEngine(to: target)
        position = target
        await checkpoint(reason: .seek)
        updateNowPlaying()
    }

    func checkpoint() async { await checkpoint(reason: .background) }
    func chooseAudioOutput() async {
        do {
            try await configureAudio()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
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
        if let item = engine.currentItem {
            engine.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak item] succeeded in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.engine.currentItem === item else { return }
                    self.hasReadyPosition = succeeded
                }
            }
        }
        updateNowPlaying()
    }



    private func resume() async {
        guard engine.currentItem != nil else {
            if let episodeID { await play(episodeID) }
            return
        }
        let currentGeneration = generation
        isLoading = true
        if !hasReadyPosition {
            await seekEngine(to: position)
            guard generation == currentGeneration else { return }
        }
        do {
            try await configureAudio()
            guard generation == currentGeneration else { return }
            engine.play()
            isPlaying = true
            isLoading = false
            error = nil
            updateNowPlaying()
        } catch {
            guard generation == currentGeneration else { return }
            isLoading = false
            self.error = error.localizedDescription
        }
    }

    private func install(url: URL, at start: TimeInterval) {
        hasReadyPosition = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        statusObserver = nil
        let item = AVPlayerItem(url: url)
        engine.replaceCurrentItem(with: item)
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
                    self.engine.pause()
                    self.isPlaying = false
                    self.isLoading = false
                    self.error = item.error?.localizedDescription ?? "Unable to play downloaded audio"
                    await self.checkpoint(reason: .pause)
                } else if item.status == .readyToPlay {
                    let measured = item.duration.seconds
                    if measured.isFinite && measured > 0 {
                        self.duration = measured
                        if let id = self.episodeID { try? await self.library.recordMediaDuration(measured, for: id) }
                    }
                }
                self.updateNowPlaying()
            }
        }
        if start > 0 {
            engine.seek(to: CMTime(seconds: start, preferredTimescale: 600)) { [weak self, weak item] succeeded in
                Task { @MainActor [weak self, weak item] in
                    guard let self, let item, self.engine.currentItem === item else { return }
                    self.hasReadyPosition = succeeded
                }
            }
        } else {
            hasReadyPosition = true
        }
    }

    private func seekEngine(to seconds: TimeInterval) async {
        let completed = await withCheckedContinuation { continuation in
            engine.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { success in continuation.resume(returning: success) }
        }
        if completed { hasReadyPosition = true }
    }

    private func receiveTime(_ time: CMTime) {
        guard isPlaying, time.seconds.isFinite, time.seconds >= 0 else { return }
        position = time.seconds
        if !periodicCheckpointPending, Date().timeIntervalSince(lastCheckpointAt) >= 15,
           abs(position - lastCheckpointPosition) >= 10 {
            periodicCheckpointPending = true
            Task {
                await checkpoint(reason: .periodic)
                periodicCheckpointPending = false
            }
        }
        updateNowPlaying()
    }

    private func checkpoint(reason: PlaybackCheckpointReason) async {
        guard let selection else { return }
        let seconds = engine.currentTime().seconds
        if hasReadyPosition && seconds.isFinite && seconds >= 0 { position = seconds }
        let checkpoint = PlaybackCheckpoint(token: selection.token, position: position,
                                            mediaDuration: duration > 0 ? duration : nil,
                                            occurredAt: Date(), reason: reason)
        let metadata = PlaybackSessionMetadata(queue: library.snapshot.queue, rate: 1,
                                               sleepDeadline: nil, sleepEndEpisode: nil,
                                               pausedAt: isPlaying ? nil : Date())
        do {
            try await library.enqueuePlaybackCheckpoint(checkpoint, metadata: metadata).value
            lastCheckpointPosition = position
            lastCheckpointAt = Date()
        } catch { self.error = error.localizedDescription }
    }

    private func finish() async {
        guard episodeID != nil else { return }
        isPlaying = false
        position = duration
        await checkpoint(reason: .ended)
        updateNowPlaying()
    }

    private func configureAudio() async throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        #if DEBUG
        // Fixture simulators may have no eligible physical watch route. AVPlayer still plays
        // downloaded media; only the route activation dialog is bypassed.
        if WatchFixtures.scenario != nil { return }
        #endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            session.activate(options: []) { activated, error in
                if activated {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? WatchAudioActivationError.unavailable)
                }
            }
        }
    }


    private func configureRemoteCommands() {
        let commands = MPRemoteCommandCenter.shared()
        commandTargets.append((commands.playCommand, commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in if let self, let id = self.episodeID { await self.play(id) } }
            return .success
        }))
        commandTargets.append((commands.pauseCommand, commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in await self?.pause() }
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
        guard let episodeID, let episode = library.episode(id: episodeID) else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [MPMediaItemPropertyTitle: episode.title,
                                    MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
                                    MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1 : 0]
        if let title = library.podcast(feedID: episodeID.feedID)?.title {
            info[MPMediaItemPropertyAlbumTitle] = title
        }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

private enum WatchAudioActivationError: LocalizedError {
    case unavailable
    var errorDescription: String? { "No audio output is available" }
}
