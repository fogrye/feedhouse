import Foundation
import Observation
import OSLog
import FeedHouseCore
import WatchConnectivity
#if os(iOS)
import UIKit
#endif

struct CompanionQueueItem: Codable, Equatable, Sendable {
    let episodeID: EpisodeID
    let title: String
    let podcastTitle: String
}

enum CompanionPlaybackState: String, Codable, Sendable { case idle, loading, buffering, playing, paused, failed }

struct CompanionRemoteSnapshot: Codable, Equatable, Sendable {
    var episodeID: EpisodeID?
    var title: String?
    var podcastTitle: String?
    var artworkURL: URL?
    var position: TimeInterval
    var duration: TimeInterval?
    /// `isPlaying` is true for loading, buffering and playing, so handoff guards don't see a starting player as idle.
    var isPlaying: Bool
    /// The iPhone player's playback state; absent from snapshots published by older builds.
    var state: CompanionPlaybackState?
    var queue: [CompanionQueueItem]
    /// Absent from snapshots published by builds that predate rate control.
    var rate: Double?
    /// iPhone wall-clock time `position` was read; the watch extrapolates from it while playing.
    var capturedAt: Date?
    /// The iPhone's output volume (0–1), so the watch can show the level its Crown sets; absent from older builds.
    var volume: Double?
    /// The iPhone's copy of the shared session; absent from builds that predate it.
    var session: CompanionPlaybackSession?
    /// `CompanionCatalog.contentDigest` of the iPhone's current catalog; absent from builds that predate it and
    /// until the iPhone has cut its first catalog. The watch pulls the catalog only when this differs from the
    /// one it imported.
    var catalogDigest: String?
}

enum CompanionCommand: Codable, Sendable {
    case togglePlayPause, skip(TimeInterval), select(EpisodeID), takeOverIfIdle(EpisodeID, TimeInterval)
    /// Pauses a loading, buffering or playing iPhone and leaves a paused one paused. Play On sends this, never the
    /// toggle: activating the Watch's output can take Bluetooth headphones from the iPhone, which pauses itself, and
    /// a toggle arriving after that resumed it.
    case pause
    case setRate(Double)
    /// The iPhone's system output volume (0–1), set from the Watch's Crown.
    case setVolume(Double)
    /// Load More: one podcast's episodes older than the date. The reply fits `CompanionCatalog.messageBudget`.
    case episodes(FeedID, before: Date, limit: Int)
    /// The watch's own listening changes, sent while the iPhone is reachable. The iPhone applies them like
    /// received user-info transfers before replying.
    case listening([CompanionListeningUpdate])
    /// One page of the iPhone's complete catalog. A nil generation builds a new catalog and returns page 0;
    /// later pages pass page 0's generation. An unknown or stale generation is an error reply. `known` is the
    /// digest of the catalog the watch holds: when the iPhone's still has it, the reply says so and carries none.
    case catalogPage(generation: UUID?, index: Int, known: String? = nil)
}

/// Speeds the Watch sets (design 08b/08e): 0.1 steps from 0.5× to 3× plus the presets, which are the iPhone's
/// speed menu and where a fast Crown spin lands.
enum CompanionPlaybackRate {
    static let presets: [Double] = [0.5, 1, 1.25, 1.5, 2]
    static let options: [Double] = Array(Set((5...30).map { Double($0) / 10 } + presets)).sorted()
    /// Any speed in range: the iPhone's dial sets speeds between the Watch's steps.
    static func isValid(_ rate: Double) -> Bool { rate.isFinite && rate >= 0.5 && rate <= 3 }
    /// The step nearest to `rate`, for a speed set elsewhere (the iPhone's 1.25×).
    static func nearestIndex(to rate: Double) -> Int {
        options.indices.min { abs(options[$0] - rate) < abs(options[$1] - rate) } ?? 5
    }
}

struct CompanionReply: Codable {
    let snapshot: CompanionRemoteSnapshot?
    let error: String?
    var page: CompanionCatalog?
    var catalogPage: CompanionCatalogPage?
    /// Page 0 was asked with the digest the iPhone's catalog still has: nothing to pull.
    var catalogUnchanged: Bool?
}

private enum CompanionPacket: Codable {
    case remote(CompanionRemoteSnapshot)
    case listening([CompanionListeningUpdate])
    /// The Watch's copy of the shared session; the iPhone's travels in its snapshots.
    case session(CompanionPlaybackSession)
}

@MainActor @Observable
final class CompanionSession {
    /// How long the Watch waits for the iPhone's answer to a playback command before it falls back to local
    /// playback. It exceeds `commandAcceptance` plus the iPhone's longest confirmation (a handoff waits up to
    /// 5 s for its clock to move), so an accepted command is always answered first.
    static let commandTimeout: TimeInterval = 12
    /// How old a playback command may be when the iPhone receives it. Older commands, those from the future
    /// beyond clock skew, and those without a send time are refused unrun.
    static let commandAcceptance: TimeInterval = 4
    private static let commandClockSkew: TimeInterval = 5
    /// How long a command waits for the link to come up: WatchConnectivity reads it down for a moment whenever
    /// the app activates (a wrist raise), and a tap then would otherwise fail although the iPhone answers.
    private static let linkWait: Duration = .seconds(2)
    /// Sync and paging replies are bulky, so background requests wait longer than a command.
    private static let requestTimeout: TimeInterval = 20

    private(set) var remote: CompanionRemoteSnapshot?
    private(set) var isReachable = false
    private(set) var isCommandPending = false
    private(set) var commandError: String?
    private(set) var transportError: String?
    /// The last command went out but no answer came back: the iPhone may have acted on it. Unlike a refusal,
    /// nothing should then start on the Watch, or both devices could play.
    private(set) var commandOutcomeUnknown = false
    /// `commandError` says the link failed, not that the iPhone refused: it clears once the iPhone is heard from,
    /// instead of covering the player while its snapshots keep arriving.
    @ObservationIgnored private var commandErrorIsLink = false

    /// WatchConnectivity's own view of the link, ignoring an earlier unanswered exchange (`isReachable` does
    /// not): a command the listener asks for explicitly is worth sending.
    var canSend: Bool {
        #if DEBUG
        if testFixtureEnabled { return remote != nil }
        #endif
        return connectivity?.activationState == .activated && connectivity?.isReachable == true
    }

    /// Content that arrives before its handler is assigned is kept and delivered on assignment.
    @ObservationIgnored var onListening: (@MainActor ([CompanionListeningUpdate]) -> Void)? {
        didSet { deliverPendingListening() }
    }
    @ObservationIgnored var onCatalog: (@MainActor (CompanionCatalog) -> Void)? {
        didSet { deliverPendingCatalog() }
    }
    /// The other device's copy of the shared session, from its snapshots (iPhone) or session packets (Watch).
    /// Only the newest one waiting is kept.
    @ObservationIgnored var onSession: (@MainActor (CompanionPlaybackSession) -> Void)? {
        didSet { deliverPendingSession() }
    }
    @ObservationIgnored var onCommand: (@MainActor (CompanionCommand) async -> CompanionReply)?
    /// Fires after session activation, a new watch install and whenever the paired device comes back into reach.
    /// `watchInstalled` is true only for the install, when the watch has no catalog however recent the last one
    /// sent was.
    @ObservationIgnored var onActivated: (@MainActor (_ watchInstalled: Bool) -> Void)? {
        didSet { deliverPendingActivation() }
    }
    /// A catalog file reached the watch (`delivered`) or failed, with the `digest` it was queued under.
    @ObservationIgnored var onCatalogTransferFinished: (@MainActor (_ digest: String?, _ delivered: Bool) -> Void)?
    /// The iPhone's now-playing for the Watch's complications (`WidgetComplicationPush`), JSON of
    /// `WidgetSnapshot.NowPlaying?`. Arrives even while the Watch app is suspended.
    @ObservationIgnored var onComplicationNowPlaying: (@MainActor (Data) -> Void)?

    @ObservationIgnored private let connectivity: WCSession?
    @ObservationIgnored private var delegate: CompanionWCDelegate?
    @ObservationIgnored private var pendingListeningTransfers: [EpisodeID: WCSessionUserInfoTransfer] = [:]
    @ObservationIgnored private var wasDeliverable = false
    /// Set by a timeout or WatchConnectivity error while the counterpart still looks reachable; cleared when
    /// it answers, reports itself reachable, or the app becomes active again.
    @ObservationIgnored private var counterpartFailed = false
    @ObservationIgnored private var pendingListening: [CompanionListeningUpdate] = []
    @ObservationIgnored private var pendingCatalog: CompanionCatalog?
    @ObservationIgnored private var pendingSession: CompanionPlaybackSession?
    /// Nil when no activation is waiting; otherwise whether any waiting one was for a watch install.
    @ObservationIgnored private var pendingActivation: Bool?
    #if DEBUG
    @ObservationIgnored private var testFixtureEnabled = false
    /// `--watch-phone-starts-later`: the fixture iPhone's one later start, scheduled by the Watch's first session.
    @ObservationIgnored private var fixturePhoneStart: Task<Void, Never>?
    /// `--watch-link-down-once`: the first command finds the link down; the fixture iPhone pushes its snapshot 3 s on.
    @ObservationIgnored private var fixtureLinkDropped = false
    #endif

    init() {
        connectivity = WCSession.isSupported() ? WCSession.default : nil
    }
    #if DEBUG
    /// Fixture mode never creates/activates WCSession, even on a paired test device.
    init(testFixture: CompanionRemoteSnapshot?) {
        connectivity = nil
        testFixtureEnabled = true
        remote = testFixture
        pendingSession = testFixture?.session
    }
    #endif

    func start() {
        #if DEBUG
        if testFixtureEnabled {
            isReachable = remote != nil
            return
        }
        #endif
        guard let connectivity else {
            transportError = "Watch connectivity is unavailable on this device."
            return
        }
        guard delegate == nil else { return }
        let delegate = CompanionWCDelegate(owner: self)
        self.delegate = delegate
        connectivity.delegate = delegate
        connectivity.activate()
        updateReachability()
    }

    func activate() {
        #if DEBUG
        if testFixtureEnabled { return }
        #endif
        guard let connectivity else { return }
        counterpartFailed = false
        if connectivity.activationState != .activated { connectivity.activate() }
        updateReachability()
        #if os(watchOS)
        receiveLatestContext(from: connectivity)
        #endif
    }

    #if os(watchOS)
    /// The iPhone's newest snapshot that reached this Watch as application context. While the app is inactive
    /// (wrist down, dimmed) the delegate may not run, and the iPhone's live message can't arrive, so a start
    /// made on the iPhone meanwhile would wait for its next snapshot; waking the app takes what the system holds.
    /// One read per activation, no polling. A snapshot already known or older changes nothing.
    private func receiveLatestContext(from connectivity: WCSession) {
        guard connectivity.activationState == .activated,
              let data = connectivity.receivedApplicationContext["packet"] as? Data,
              case .remote(let snapshot)? = try? JSONDecoder().decode(CompanionPacket.self, from: data) else { return }
        if let incoming = snapshot.capturedAt, let current = remote?.capturedAt, incoming <= current { return }
        receive(data)
    }
    #endif

    /// Latest state travels twice: application context for background delivery, and a message for immediate
    /// delivery while the counterpart is reachable.
    func publish(_ snapshot: CompanionRemoteSnapshot) {
        guard let connectivity, canDeliver else { return }
        do {
            let packet = try JSONEncoder().encode(CompanionPacket.remote(snapshot))
            try connectivity.updateApplicationContext(["packet": packet])
            if connectivity.isReachable {
                connectivity.sendMessage(["packet": packet], replyHandler: nil, errorHandler: { @Sendable _ in })
            }
        } catch {
            transportError = error.localizedDescription
        }
    }

    /// The Watch's copy of the shared session, like the iPhone's snapshot: application context for background
    /// delivery, so the iPhone gets it when its app next runs, and a message while the iPhone is reachable.
    func publishSession(_ session: CompanionPlaybackSession) {
        #if DEBUG
        if testFixtureEnabled {
            startFixturePhoneLater()
            return
        }
        #endif
        guard let connectivity, canDeliver else { return }
        do {
            let packet = try JSONEncoder().encode(CompanionPacket.session(session))
            try connectivity.updateApplicationContext(["packet": packet])
            if connectivity.isReachable {
                connectivity.sendMessage(["packet": packet], replyHandler: nil, errorHandler: { @Sendable _ in })
            }
        } catch {
            transportError = error.localizedDescription
        }
    }

    func transferListening(_ changes: [CompanionListeningUpdate]) {
        guard let connectivity, canDeliver else { return }
        do {
            let encoded = try JSONEncoder().encode(CompanionPacket.listening(changes))
            if changes.count == 1, let id = changes.first?.episodeID {
                pendingListeningTransfers[id]?.cancel()
                pendingListeningTransfers[id] = connectivity.transferUserInfo(["packet": encoded])
            } else {
                connectivity.transferUserInfo(["packet": encoded])
            }
        } catch { transportError = error.localizedDescription }
    }

    #if os(iOS)
    /// Wakes the Watch to update its complications with the iPhone's now-playing. The system budgets these (about
    /// 50 a day) and only delivers them while a FeedHouse complication is on the active face, so callers send one
    /// only when the episode, play/pause or rate changes. False when nothing was queued.
    @discardableResult
    func pushComplicationNowPlaying(_ data: Data) -> Bool {
        guard let connectivity, canDeliver, connectivity.isComplicationEnabled else { return false }
        let info = [WidgetComplicationPush.key: data]
        if connectivity.remainingComplicationUserInfoTransfers > 0 {
            connectivity.transferCurrentComplicationUserInfo(info)
        } else {
            connectivity.transferUserInfo(info)
        }
        return true
    }
    #endif

    /// A file transfer has no size limit and queues while the watch is away. Only the newest catalog matters, so
    /// an undelivered older one is cancelled, and one already queued with the same digest is kept. True when a
    /// transfer of this catalog is queued; `onCatalogTransferFinished` reports how it ends.
    @discardableResult
    func transferCatalog(_ catalog: CompanionCatalog) -> Bool {
        guard let connectivity, canDeliver else { return false }
        let outstanding = connectivity.outstandingFileTransfers
        if let digest = catalog.digest,
           outstanding.contains(where: { $0.file.metadata?["digest"] as? String == digest }) {
            return true
        }
        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("companion-catalog-\(UUID().uuidString).json")
            try JSONEncoder().encode(catalog).write(to: url)
            for transfer in outstanding { transfer.cancel() }
            connectivity.transferFile(url, metadata: catalog.digest.map { ["digest": $0] })
            return true
        } catch {
            transportError = error.localizedDescription
            return false
        }
    }

    /// Whether the system holds content for this device that has not been delivered yet.
    var hasContentPending: Bool { connectivity?.hasContentPending ?? false }

    /// True when the iPhone answered without error. False with `commandError` set when the command failed;
    /// false without one when it was dropped because another command was in flight.
    @discardableResult func togglePlayPause() async -> Bool { await send(.togglePlayPause) }
    @discardableResult func pause() async -> Bool { await send(.pause) }
    @discardableResult func skip(_ seconds: TimeInterval) async -> Bool { await send(.skip(seconds)) }
    @discardableResult func select(_ id: EpisodeID) async -> Bool { await send(.select(id)) }
    @discardableResult func setRate(_ rate: Double) async -> Bool { await send(.setRate(rate)) }
    @discardableResult func takeOverIfIdle(_ id: EpisodeID, at position: TimeInterval) async -> Bool {
        await send(.takeOverIfIdle(id, position))
    }
    /// Volume steps go out while the Crown turns, so they neither wait for nor block Play/Pause.
    @discardableResult func setVolume(_ level: Double) async -> Bool { await request(.setVolume(level)) != nil }
    func page(of feedID: FeedID, before date: Date) async -> CompanionCatalog? {
        await request(.episodes(feedID, before: date, limit: 20))?.page
    }
    /// True when the iPhone acknowledged and applied the changes.
    func sendListening(_ updates: [CompanionListeningUpdate]) async -> Bool {
        await request(.listening(updates)) != nil
    }

    enum CatalogPageReply {
        /// Page 0 was asked with the digest of the iPhone's current catalog.
        case unchanged
        case page(CompanionCatalogPage, bytes: Int)
    }

    /// One page of the complete catalog and the size of the reply that carried it. Page 0 asked with `known`, the
    /// digest of the catalog the watch holds, is `.unchanged` while the iPhone's catalog still has it; an iPhone
    /// build that predates the digest sends page 0 regardless.
    func catalogPage(generation: UUID?, index: Int, known: String? = nil) async -> CatalogPageReply? {
        guard let result = await exchange(.catalogPage(generation: generation, index: index, known: known)) else {
            return nil
        }
        if result.reply.catalogUnchanged == true { return .unchanged }
        guard let page = result.reply.catalogPage else { return nil }
        return .page(page, bytes: result.bytes)
    }

    private func send(_ command: CompanionCommand) async -> Bool {
        #if DEBUG
        if testFixtureEnabled {
            guard let current = remote else {
                commandError = "iPhone is not reachable. Open FeedHouse on iPhone to use the remote."
                commandErrorIsLink = true
                return false
            }
            if !fixtureLinkDropped, ProcessInfo.processInfo.arguments.contains("--watch-link-down-once") {
                fixtureLinkDropped = true
                failOnLink(command)
                counterpartFailed = true
                updateReachability()
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(3))
                    guard let self, let packet = try? JSONEncoder().encode(CompanionPacket.remote(current)) else {
                        return
                    }
                    self.receiveMessage(packet)
                }
                return false
            }
            let reply = CompanionFixtureCommands.apply(command, to: current)
            commandError = reply.error
            if reply.error == nil {
                remote = reply.snapshot
                receiveSession(reply.snapshot?.session)
            }
            // The iPhone acted, as its later snapshot shows, but its answer never came.
            if reply.error == nil, case .takeOverIfIdle = command,
               ProcessInfo.processInfo.arguments.contains("--watch-phone-answer-lost") {
                commandError = "iPhone didn't answer."
                commandOutcomeUnknown = true
                return false
            }
            return reply.error == nil
        }
        #endif
        guard let connectivity, connectivity.activationState == .activated else {
            failOnLink(command)
            return false
        }
        guard !isCommandPending else { return false }
        isCommandPending = true
        commandError = nil
        commandErrorIsLink = false
        commandOutcomeUnknown = false
        defer { isCommandPending = false }
        guard await linkUp(connectivity) else {
            failOnLink(command)
            return false
        }
        do {
            guard let data = try await transport(command, timeout: Self.commandTimeout) else {
                commandError = "iPhone returned an invalid response."
                commandOutcomeUnknown = true
                return false
            }
            let acknowledgement = try JSONDecoder().decode(CompanionReply.self, from: data)
            commandError = acknowledgement.error
            guard acknowledgement.error == nil else { return false }
            if let snapshot = acknowledgement.snapshot {
                remote = snapshot
                receiveSession(snapshot.session)
            }
            return true
        } catch {
            commandError = error.localizedDescription
            commandErrorIsLink = error is WCError || error is CompanionTransportError
            // The message may have reached the iPhone and only its answer got lost.
            commandOutcomeUnknown = error is CompanionTransportError || error is DecodingError
                || (error as? WCError)?.code == .messageReplyTimedOut
            return false
        }
    }

    private func linkUp(_ connectivity: WCSession) async -> Bool {
        let deadline = ContinuousClock.now + Self.linkWait
        while !connectivity.isReachable, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return connectivity.isReachable
    }

    private func failOnLink(_ command: CompanionCommand) {
        Logger.companion.notice("\(command.logName, privacy: .public) not sent: iPhone link down")
        commandError = "iPhone is not reachable. Open FeedHouse on iPhone to use the remote."
        commandErrorIsLink = true
        isReachable = false
    }

    /// Sync and paging traffic: it neither blocks nor is blocked by a Play/Pause command and never surfaces as
    /// `commandError`. Nil when unreachable, on any transport or decoding failure, or when the reply is an error.
    private func request(_ command: CompanionCommand) async -> CompanionReply? {
        await exchange(command)?.reply
    }

    /// `request` with the encoded size of the reply, for the log of a catalog pull.
    private func exchange(_ command: CompanionCommand) async -> (reply: CompanionReply, bytes: Int)? {
        #if DEBUG
        if testFixtureEnabled {
            guard let current = remote else { return nil }
            let reply = CompanionFixtureCommands.apply(command, to: current)
            return reply.error == nil ? (reply, 0) : nil
        }
        #endif
        guard let connectivity, connectivity.activationState == .activated, connectivity.isReachable else {
            updateReachability()
            return nil
        }
        do {
            guard let data = try await transport(command, timeout: Self.requestTimeout) else { return nil }
            let reply = try JSONDecoder().decode(CompanionReply.self, from: data)
            return reply.error == nil ? (reply, data.count) : nil
        } catch {
            return nil
        }
    }

    /// Sends a command stamped with its send time and awaits the reply. Throws on a WatchConnectivity error or
    /// when nothing arrives within `timeout`; either marks the counterpart failed.
    private func transport(_ command: CompanionCommand, timeout: TimeInterval) async throws -> Data? {
        guard let connectivity else { return nil }
        let payload = try JSONEncoder().encode(command)
        let message: [String: Any] = ["command": payload, "sentAt": Date().timeIntervalSince1970]
        let started = Date()
        let reply: Data?
        do {
            // WatchConnectivity calls both handlers on its own queue, possibly long after the timeout resumed
            // the caller: `@Sendable` keeps them from inheriting main-actor isolation, which would trap there,
            // and the one-shot ignores whichever of reply, error and timeout comes second.
            reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                let pending = CompanionPendingReply(continuation)
                connectivity.sendMessage(message, replyHandler: { @Sendable [weak self] response in
                    pending.resume(with: .success(response["reply"] as? Data))
                    // Also after the timeout gave up: a late answer still proves the counterpart is back.
                    Task { @MainActor [weak self] in self?.counterpartAnswered() }
                }, errorHandler: { @Sendable error in
                    pending.resume(with: .failure(error))
                })
                pending.expire(after: timeout)
            }
        } catch {
            let took = Int(Date().timeIntervalSince(started) * 1000)
            Logger.companion.notice(
                "\(command.logName, privacy: .public) failed after \(took) ms: \(error.localizedDescription, privacy: .public)"
            )
            counterpartFailed = true
            updateReachability()
            throw error
        }
        counterpartAnswered()
        return reply
    }

    /// Also clears a link failure the listener is still looking at: the iPhone is evidently there.
    fileprivate func counterpartAnswered() {
        clearLinkError()
        guard counterpartFailed else { return }
        counterpartFailed = false
        updateReachability()
    }

    private func clearLinkError() {
        guard commandErrorIsLink, !isCommandPending else { return }
        commandError = nil
        commandErrorIsLink = false
    }

    /// A message the counterpart pushed: proof the link works, whatever an earlier exchange that timed out left
    /// behind. Without this the Watch kept reading the iPhone as unreachable, while the iPhone's snapshots arrived,
    /// until the app next became active; the route then fell back to the Watch's own player after the hold.
    fileprivate func receiveMessage(_ data: Data) {
        counterpartAnswered()
        receive(data)
    }

    /// Sending without an installed counterpart fails and logs on every attempt, including background clock ticks.
    private var canDeliver: Bool {
        guard let connectivity, connectivity.activationState == .activated else { return false }
        #if os(iOS)
        return connectivity.isPaired && connectivity.isWatchAppInstalled
        #else
        return true
        #endif
    }

    #if os(iOS)
    /// Export once when the watch app becomes installed; other watch-state changes don't need a resync.
    fileprivate func watchStateChanged() {
        let deliverable = canDeliver
        defer { wasDeliverable = deliverable }
        if deliverable && !wasDeliverable { announceActivation(watchInstalled: true) }
    }
    #endif

    /// The counterpart reporting itself reachable earns it another chance after an earlier failure.
    fileprivate func reachabilityChanged() {
        if connectivity?.isReachable == true {
            counterpartFailed = false
            clearLinkError()
        }
        updateReachability()
    }

    /// `announcing: false` records a reachability change without the "came back into reach" activation, for
    /// callers that announce the transition themselves.
    fileprivate func updateReachability(announcing: Bool = true) {
        #if DEBUG
        if testFixtureEnabled {
            isReachable = remote != nil && !counterpartFailed
            return
        }
        #endif
        let wasReachable = isReachable
        isReachable = connectivity?.activationState == .activated && connectivity?.isReachable == true
            && !counterpartFailed
        if isReachable != wasReachable {
            let link = connectivity?.isReachable == true ? "link up" : "link down"
            let detail = "counterpart \(isReachable ? "reachable" : "unreachable") (\(link)"
                + (counterpartFailed ? ", last exchange failed)" : ")")
            Logger.companion.notice("\(detail, privacy: .public)")
        }
        if announcing && isReachable && !wasReachable { announceActivation(watchInstalled: false) }
    }

    fileprivate func activated(error: Error?) {
        transportError = error?.localizedDescription
        updateReachability(announcing: false)
        guard error == nil else { return }
        wasDeliverable = canDeliver
        if let data = connectivity?.receivedApplicationContext["packet"] as? Data { receive(data) }
        announceActivation(watchInstalled: false)
    }

    private func announceActivation(watchInstalled: Bool) {
        if let onActivated {
            onActivated(watchInstalled)
        } else {
            pendingActivation = (pendingActivation ?? false) || watchInstalled
        }
    }

    private func deliverPendingActivation() {
        guard let onActivated, let watchInstalled = pendingActivation else { return }
        pendingActivation = nil
        onActivated(watchInstalled)
    }

    private func deliverPendingListening() {
        guard let onListening, !pendingListening.isEmpty else { return }
        let updates = pendingListening
        pendingListening = []
        onListening(updates)
    }

    private func deliverPendingCatalog() {
        guard let onCatalog, let catalog = pendingCatalog else { return }
        pendingCatalog = nil
        onCatalog(catalog)
    }

    private func receiveSession(_ session: CompanionPlaybackSession?) {
        guard let session else { return }
        if let pending = pendingSession, pending.changedAt > session.changedAt { return }
        pendingSession = session
        deliverPendingSession()
    }

    #if DEBUG
    /// `--watch-phone-starts-later`, once, 12 s after the Watch first sends its session (it played): an exchange has
    /// timed out, so the link reads unreachable, and then the fixture iPhone's listener starts "What the forest
    /// remembers" and pushes its snapshot as a live message, as when they pick the iPhone up while the Watch plays.
    private func startFixturePhoneLater() {
        guard fixturePhoneStart == nil, ProcessInfo.processInfo.arguments.contains("--watch-phone-starts-later")
        else { return }
        fixturePhoneStart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(11))
            guard !Task.isCancelled, let self else { return }
            self.counterpartFailed = true
            self.updateReachability()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let current = self.remote,
                  let item = current.queue.first(where: { $0.episodeID.guid == "forest-remembers" }) else { return }
            let reply = CompanionFixtureCommands.apply(.select(item.episodeID), to: current)
            guard reply.error == nil, let snapshot = reply.snapshot,
                  let packet = try? JSONEncoder().encode(CompanionPacket.remote(snapshot)) else { return }
            self.receiveMessage(packet)
        }
    }
    #endif

    private func deliverPendingSession() {
        guard let onSession, let session = pendingSession else { return }
        pendingSession = nil
        onSession(session)
    }

    fileprivate func receive(_ data: Data) {
        do {
            switch try JSONDecoder().decode(CompanionPacket.self, from: data) {
            case .remote(let snapshot):
                // Messages and application context can arrive out of order.
                if let incoming = snapshot.capturedAt, let current = remote?.capturedAt, incoming < current { return }
                remote = snapshot
                receiveSession(snapshot.session)
            case .listening(let updates):
                pendingListening += updates
                deliverPendingListening()
            case .session(let session):
                receiveSession(session)
            }
        } catch { transportError = error.localizedDescription }
    }

    func reportImportFailure(_ error: Error) { transportError = error.localizedDescription }

    /// The watch played locally instead, so the iPhone's refusal is no longer the listener's problem.
    func clearCommandError() {
        commandError = nil
        commandErrorIsLink = false
    }

    fileprivate func receiveCatalog(_ data: Data) {
        do {
            pendingCatalog = try JSONDecoder().decode(CompanionCatalog.self, from: data)
            deliverPendingCatalog()
        } catch { transportError = error.localizedDescription }
    }

    private func isAcceptable(_ sentAt: TimeInterval?) -> Bool {
        guard let sentAt else { return false }
        let age = Date().timeIntervalSince1970 - sentAt
        return age <= Self.commandAcceptance && age >= -Self.commandClockSkew
    }

    /// Playback commands outside `commandAcceptance`, or without a send time, are refused unrun.
    fileprivate func handle(_ data: Data, sentAt: TimeInterval?) async -> Data {
        do {
            let command = try JSONDecoder().decode(CompanionCommand.self, from: data)
            #if os(iOS)
            let received = Date()
            if let name = command.diagnosticName {
                let age = sentAt.map { String(format: "%.1f s old", received.timeIntervalSince1970 - $0) } ?? "undated"
                Diagnostics.log(.companion, "\(name) from Watch, \(age), \(Self.appState)")
            }
            #endif
            if command.expires, !isAcceptable(sentAt) {
                return try JSONEncoder().encode(CompanionReply(snapshot: nil, error: "The Watch's request expired."))
            }
            let reply = await onCommand?(command) ?? CompanionReply(snapshot: nil, error: "Remote playback is unavailable.")
            #if os(iOS)
            if let name = command.diagnosticName {
                let took = Int(Date().timeIntervalSince(received) * 1000)
                Diagnostics.log(.companion, "\(name) answered in \(took) ms: \(reply.error ?? "ok")")
            }
            #endif
            return try JSONEncoder().encode(reply)
        } catch {
            return (try? JSONEncoder().encode(CompanionReply(snapshot: nil, error: error.localizedDescription))) ?? Data()
        }
    }

    #if os(iOS)
    /// Whether the iPhone app was woken in the background and whether the iPhone is locked, for the diagnostics
    /// of a Watch command.
    static var appState: String {
        let state = switch UIApplication.shared.applicationState {
        case .active: "app active"
        case .inactive: "app inactive"
        case .background: "app in background"
        @unknown default: "app state unknown"
        }
        return UIApplication.shared.isProtectedDataAvailable ? state : state + ", locked"
    }
    #endif
}

private final class CompanionWCDelegate: NSObject, WCSessionDelegate {
    private weak var owner: CompanionSession?
    init(owner: CompanionSession) { self.owner = owner }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak owner] in owner?.activated(error: error) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak owner] in owner?.reachabilityChanged() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context["packet"] as? Data else { return }
        Task { @MainActor [weak owner] in owner?.receive(data) }
    }

    func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        if let data = info[WidgetComplicationPush.key] as? Data {
            Task { @MainActor [weak owner] in owner?.onComplicationNowPlaying?(data) }
            return
        }
        guard let data = info["packet"] as? Data else { return }
        Task { @MainActor [weak owner] in owner?.receive(data) }
    }

    /// The received file is deleted when this returns, so it is read here, before hopping to the main actor.
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let data = try? Data(contentsOf: file.fileURL) else { return }
        Task { @MainActor [weak owner] in owner?.receiveCatalog(data) }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
        let digest = fileTransfer.file.metadata?["digest"] as? String
        let delivered = error == nil
        Task { @MainActor [weak owner] in owner?.onCatalogTransferFinished?(digest, delivered) }
    }

    /// A pushed state update; unlike a command it has no reply.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let data = message["packet"] as? Data else { return }
        Task { @MainActor [weak owner] in owner?.receiveMessage(data) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        guard let data = message["command"] as? Data else {
            replyHandler(["reply": Data()])
            return
        }
        let sentAt = message["sentAt"] as? TimeInterval
        let reply = CompanionReplyDelivery(replyHandler)
        Task { @MainActor [weak owner] in
            let result = await owner?.handle(data, sentAt: sentAt) ?? Data()
            reply.send(result)
        }
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak owner] in owner?.watchStateChanged() }
    }
    #endif
}

/// WatchConnectivity permits asynchronous replies from another queue. The SDK callback
/// predates Sendable; this owner transfers it once and prevents concurrent/double replies.
private final class CompanionReplyDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (([String: Any]) -> Void)?

    init(_ handler: @escaping ([String: Any]) -> Void) { self.handler = handler }

    func send(_ data: Data) {
        let reply = lock.withLock {
            let reply = handler
            handler = nil
            return reply
        }
        reply?(["reply": data])
    }
}

/// Resumes the awaiting caller exactly once. The WatchConnectivity reply and error handlers and the timeout
/// race for it; the losers, which may fire much later, do nothing.
private final class CompanionPendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Error>?
    private var timeout: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Data?, Error>) { self.continuation = continuation }

    func resume(with result: Result<Data?, Error>) {
        let (pendingContinuation, pendingTimeout) = lock.withLock {
            let taken = (self.continuation, self.timeout)
            self.continuation = nil
            self.timeout = nil
            return taken
        }
        pendingTimeout?.cancel()
        pendingContinuation?.resume(with: result)
    }

    func expire(after seconds: TimeInterval) {
        let task = Task { [self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            resume(with: .failure(CompanionTransportError.timedOut))
        }
        lock.withLock {
            if continuation == nil { task.cancel() } else { timeout = task }
        }
    }
}

private enum CompanionTransportError: LocalizedError {
    case timedOut

    var errorDescription: String? { "iPhone didn't answer." }
}

private extension CompanionCommand {
    /// Playback commands act on the listener's player; a late delivery must not run them.
    var expires: Bool {
        switch self {
        case .togglePlayPause, .pause, .skip, .select, .takeOverIfIdle, .setRate, .setVolume: true
        case .episodes, .listening, .catalogPage: false
        }
    }

    /// The command's name for logs, without episode identifiers.
    var logName: String {
        switch self {
        case .togglePlayPause: "Play/Pause"
        case .pause: "Pause"
        case .skip: "Skip"
        case .select: "Play episode"
        case .takeOverIfIdle: "Take over"
        case .setRate: "Speed"
        case .setVolume: "Volume"
        case .episodes: "Older episodes"
        case .listening: "Listening sync"
        case .catalogPage: "Catalog page"
        }
    }

    /// The playback commands worth a diagnostics line. Crown volume steps and sync traffic are too frequent.
    var diagnosticName: String? {
        switch self {
        case .setVolume, .episodes, .listening, .catalogPage: nil
        case .togglePlayPause, .pause, .skip, .select, .takeOverIfIdle, .setRate: logName
        }
    }
}

#if DEBUG
/// UI fixture reducer shares the command contract, but has no connectivity side effects. Like the iPhone, it
/// replies with its live position stamped with `capturedAt`.
enum CompanionFixtureCommands {
    static func apply(_ command: CompanionCommand, to stored: CompanionRemoteSnapshot) -> CompanionReply {
        let now = Date()
        var current = stored
        if stored.isPlaying, let at = stored.capturedAt {
            current.position = max(0, min(stored.position + now.timeIntervalSince(at) * (stored.rate ?? 1),
                                          stored.duration ?? .greatestFiniteMagnitude))
        }
        current.capturedAt = now
        var next = current
        switch command {
        case .togglePlayPause:
            guard current.episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            let playing = switch current.state {
            case .loading, .buffering, .playing: true
            case .idle, .paused, .failed: false
            case nil: current.isPlaying
            }
            next.state = playing ? .paused : .playing
            next.isPlaying = !playing
            next.session = session(of: next, at: now)
        case .pause:
            guard current.episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            next.state = .paused
            next.isPlaying = false
            next.session = session(of: next, at: now)
        case .skip(let seconds):
            guard current.episodeID != nil, seconds.isFinite, seconds != 0 else {
                return .init(snapshot: current, error: "Nothing is available to skip.")
            }
            next.position = max(0, min(current.position + seconds, current.duration ?? .greatestFiniteMagnitude))
        case .select(let id):
            return select(id, at: 0, in: current)
        case .takeOverIfIdle(let id, let start):
            guard !current.isPlaying else { return .init(snapshot: current, error: nil) }
            guard start.isFinite, start >= 0 else {
                return .init(snapshot: current, error: "Invalid playback position.")
            }
            // A locked iPhone whose audio never starts refuses after its confirmation wait.
            if ProcessInfo.processInfo.arguments.contains("--watch-phone-silent") {
                return .init(snapshot: current, error: "iPhone didn't start playing.")
            }
            return select(id, at: start, in: current)
        case .setRate(let requested):
            guard CompanionPlaybackRate.isValid(requested) else {
                return .init(snapshot: current, error: "Unsupported playback speed.")
            }
            next.rate = requested
        case .setVolume(let level):
            next.volume = min(max(level, 0), 1)
        case .episodes:
            return CompanionReply(snapshot: current, error: nil, page: CompanionCatalog(feeds: [], complete: false))
        case .listening:
            return CompanionReply(snapshot: current, error: nil)
        case .catalogPage:
            let page = CompanionCatalogPage(generation: UUID(), index: 0, count: 1, createdAt: Date(), feeds: [])
            return CompanionReply(snapshot: current, error: nil, catalogPage: page)
        }
        return CompanionReply(snapshot: next, error: nil)
    }

    private static func select(
        _ id: EpisodeID, at position: TimeInterval, in current: CompanionRemoteSnapshot
    ) -> CompanionReply {
        guard let item = current.queue.first(where: { $0.episodeID == id }) else {
            return .init(snapshot: current, error: "Episode is not in the iPhone library.")
        }
        var next = current
        next.episodeID = id
        next.title = item.title
        next.podcastTitle = item.podcastTitle
        next.duration = nil
        next.position = position
        next.isPlaying = true
        next.state = .playing
        next.session = session(of: next, at: Date())
        return CompanionReply(snapshot: next, error: nil)
    }

    /// Like the iPhone, playing, pausing or choosing an episode makes its session the newest.
    static func session(of snapshot: CompanionRemoteSnapshot, at date: Date) -> CompanionPlaybackSession {
        CompanionPlaybackSession(
            episodeID: snapshot.episodeID,
            queue: QueueState(current: snapshot.episodeID, upcoming: snapshot.queue.map(\.episodeID)).upcoming,
            changedAt: date
        )
    }
}
#endif
