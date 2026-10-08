import Foundation
import Observation
import FeedHouseCore
import WatchConnectivity

struct CompanionQueueItem: Codable, Equatable, Sendable {
    let episodeID: EpisodeID
    let title: String
    let podcastTitle: String
}

struct CompanionRemoteSnapshot: Codable, Equatable, Sendable {
    var episodeID: EpisodeID?
    var title: String?
    var podcastTitle: String?
    var artworkURL: URL?
    var position: TimeInterval
    var duration: TimeInterval?
    var isPlaying: Bool
    var queue: [CompanionQueueItem]
    /// Absent from snapshots published by builds that predate rate control.
    var rate: Double?
}

enum CompanionCommand: Codable, Sendable {
    case play, pause, skip(TimeInterval), select(EpisodeID), takeOverIfIdle(EpisodeID, TimeInterval)
    case setRate(Double)
    /// A page of one podcast's episodes older than the date, for the watch's "Load more".
    case episodes(FeedID, before: Date, limit: Int)
    /// The watch has no catalog yet (a fresh or reset library) and asks for one.
    case sendCatalog
}

enum CompanionPlaybackRate {
    static let options: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    static func isValid(_ rate: Double) -> Bool { options.contains(rate) }
}

struct CompanionReply: Codable {
    let snapshot: CompanionRemoteSnapshot?
    let error: String?
    var page: CompanionCatalog?
}

private enum CompanionPacket: Codable {
    case remote(CompanionRemoteSnapshot)
    case listening([CompanionListeningUpdate])
}

@MainActor @Observable
final class CompanionSession {
    private(set) var remote: CompanionRemoteSnapshot?
    private(set) var isReachable = false
    private(set) var isCommandPending = false
    private(set) var commandError: String?
    private(set) var transportError: String?

    @ObservationIgnored var onListening: (@MainActor ([CompanionListeningUpdate]) -> Void)?
    @ObservationIgnored var onCatalog: (@MainActor (CompanionCatalog) -> Void)?
    @ObservationIgnored var onCommand: (@MainActor (CompanionCommand) async -> CompanionReply)?
    /// `true` after session activation or a new watch install, when the other side may have nothing yet;
    /// `false` when the paired device only came back into reach.
    @ObservationIgnored var onActivated: (@MainActor (_ isNewSession: Bool) -> Void)?

    @ObservationIgnored private let connectivity: WCSession?
    @ObservationIgnored private var delegate: CompanionWCDelegate?
    @ObservationIgnored private var pendingListeningTransfers: [EpisodeID: WCSessionUserInfoTransfer] = [:]
    @ObservationIgnored private var wasDeliverable = false
    #if DEBUG
    @ObservationIgnored private var testFixtureEnabled = false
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
        if connectivity.activationState != .activated { connectivity.activate() }
        updateReachability()
    }

    func publish(_ snapshot: CompanionRemoteSnapshot) {
        guard let connectivity, canDeliver else { return }
        do {
            try connectivity.updateApplicationContext(["packet": JSONEncoder().encode(CompanionPacket.remote(snapshot))])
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

    /// A file transfer has no size limit and queues while the watch is away. Only the newest catalog matters, so
    /// an undelivered older one is cancelled.
    func transferCatalog(_ catalog: CompanionCatalog) {
        guard let connectivity, canDeliver else { return }
        do {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("companion-catalog-\(UUID().uuidString).json")
            try JSONEncoder().encode(catalog).write(to: url)
            for transfer in connectivity.outstandingFileTransfers { transfer.cancel() }
            connectivity.transferFile(url, metadata: nil)
        } catch { transportError = error.localizedDescription }
    }

    func play() async { await send(.play) }
    func pause() async { await send(.pause) }
    func skip(_ seconds: TimeInterval) async { await send(.skip(seconds)) }
    func select(_ id: EpisodeID) async { await send(.select(id)) }
    func setRate(_ rate: Double) async { await send(.setRate(rate)) }
    func takeOverIfIdle(_ id: EpisodeID, at position: TimeInterval) async {
        await send(.takeOverIfIdle(id, position))
    }
    func requestCatalog() async { await send(.sendCatalog) }
    func page(of feedID: FeedID, before date: Date) async -> CompanionCatalog? {
        await send(.episodes(feedID, before: date, limit: 20))?.page
    }

    @discardableResult
    private func send(_ command: CompanionCommand) async -> CompanionReply? {
        #if DEBUG
        if testFixtureEnabled {
            guard let current = remote else {
                commandError = "iPhone is not reachable. Open FeedHouse on iPhone to use the remote."
                return nil
            }
            let reply = CompanionFixtureCommands.apply(command, to: current)
            commandError = reply.error
            if reply.error == nil { remote = reply.snapshot }
            return reply
        }
        #endif
        guard let connectivity, connectivity.activationState == .activated, connectivity.isReachable else {
            commandError = "iPhone is not reachable. Open FeedHouse on iPhone to use the remote."
            isReachable = false
            return nil
        }
        guard !isCommandPending else { return nil }
        isCommandPending = true
        commandError = nil
        defer { isCommandPending = false }
        do {
            let payload = try JSONEncoder().encode(command)
            // WatchConnectivity calls both handlers on its own queue: `@Sendable` keeps them from inheriting
            // main-actor isolation, which would trap there.
            let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                connectivity.sendMessage(["command": payload], replyHandler: { @Sendable message in
                    continuation.resume(returning: message["reply"] as? Data)
                }, errorHandler: { @Sendable error in
                    continuation.resume(throwing: error)
                })
            }
            guard let data = reply else {
                commandError = "iPhone returned an invalid response."
                return nil
            }
            let acknowledgement = try JSONDecoder().decode(CompanionReply.self, from: data)
            commandError = acknowledgement.error
            if acknowledgement.error == nil, let snapshot = acknowledgement.snapshot { remote = snapshot }
            return acknowledgement
        } catch {
            commandError = error.localizedDescription
            updateReachability()
            return nil
        }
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
        if deliverable && !wasDeliverable { onActivated?(true) }
    }
    #endif

    fileprivate func updateReachability() {
        let wasReachable = isReachable
        isReachable = connectivity?.activationState == .activated && connectivity?.isReachable == true
        if isReachable && !wasReachable { onActivated?(false) }
    }

    fileprivate func activated(error: Error?) {
        transportError = error?.localizedDescription
        let wasReachable = isReachable
        updateReachability()
        guard error == nil else { return }
        wasDeliverable = canDeliver
        if let data = connectivity?.receivedApplicationContext["packet"] as? Data { receive(data) }
        if !isReachable || wasReachable { onActivated?(true) }
    }

    fileprivate func receive(_ data: Data) {
        do {
            switch try JSONDecoder().decode(CompanionPacket.self, from: data) {
            case .remote(let snapshot): remote = snapshot
            case .listening(let updates): onListening?(updates)
            }
        } catch { transportError = error.localizedDescription }
    }

    func reportImportFailure(_ error: Error) { transportError = error.localizedDescription }

    fileprivate func receiveCatalog(_ data: Data) {
        do { onCatalog?(try JSONDecoder().decode(CompanionCatalog.self, from: data)) }
        catch { transportError = error.localizedDescription }
    }

    fileprivate func handle(_ data: Data) async -> Data {
        do {
            let command = try JSONDecoder().decode(CompanionCommand.self, from: data)
            let reply = await onCommand?(command) ?? CompanionReply(snapshot: nil, error: "Remote playback is unavailable.")
            return try JSONEncoder().encode(reply)
        } catch {
            return (try? JSONEncoder().encode(CompanionReply(snapshot: nil, error: error.localizedDescription))) ?? Data()
        }
    }
}

private final class CompanionWCDelegate: NSObject, WCSessionDelegate {
    private weak var owner: CompanionSession?
    init(owner: CompanionSession) { self.owner = owner }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak owner] in owner?.activated(error: error) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak owner] in owner?.updateReachability() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        guard let data = context["packet"] as? Data else { return }
        Task { @MainActor [weak owner] in owner?.receive(data) }
    }

    func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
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
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        guard let data = message["command"] as? Data else {
            replyHandler(["reply": Data()])
            return
        }
        let reply = CompanionReplyDelivery(replyHandler)
        Task { @MainActor [weak owner] in
            let result = await owner?.handle(data) ?? Data()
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

#if DEBUG
/// UI fixture reducer shares the command contract, but has no connectivity side effects.
enum CompanionFixtureCommands {
    static func apply(_ command: CompanionCommand, to current: CompanionRemoteSnapshot) -> CompanionReply {
        var next = current
        switch command {
        case .play:
            guard current.episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            next.isPlaying = true
        case .pause:
            guard current.episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            next.isPlaying = false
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
            return select(id, at: start, in: current)
        case .setRate(let requested):
            guard CompanionPlaybackRate.isValid(requested) else {
                return .init(snapshot: current, error: "Unsupported playback speed.")
            }
            next.rate = requested
        case .episodes:
            return CompanionReply(snapshot: current, error: nil, page: CompanionCatalog(feeds: [], complete: false))
        case .sendCatalog:
            return CompanionReply(snapshot: current, error: nil)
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
        return CompanionReply(snapshot: next, error: nil)
    }
}
#endif
