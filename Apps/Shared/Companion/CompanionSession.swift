import Foundation
import Observation
import PodKnotCore
import WatchConnectivity

struct CompanionQueueItem: Codable, Equatable, Sendable {
    let episodeID: EpisodeID
    let title: String
    let podcastTitle: String
}

struct CompanionRemoteSnapshot: Codable, Equatable, Sendable {
    let episodeID: EpisodeID?
    let title: String?
    let podcastTitle: String?
    let artworkURL: URL?
    let position: TimeInterval
    let duration: TimeInterval?
    let isPlaying: Bool
    let queue: [CompanionQueueItem]
    /// Absent from snapshots published by builds that predate rate control.
    let rate: Double?
}

enum CompanionCommand: Codable, Sendable {
    case play, pause, skip(TimeInterval), select(EpisodeID), takeOverIfIdle(EpisodeID, TimeInterval)
    case setRate(Double)
}

enum CompanionPlaybackRate {
    static let options: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    static func isValid(_ rate: Double) -> Bool { options.contains(rate) }
}

struct CompanionReply: Codable {
    let snapshot: CompanionRemoteSnapshot?
    let error: String?
}

private enum CompanionPacket: Codable {
    case remote(CompanionRemoteSnapshot)
    case listening([CompanionListeningUpdate])
    case feeds([URL])
}

@MainActor @Observable
final class CompanionSession {
    private(set) var remote: CompanionRemoteSnapshot?
    private(set) var isReachable = false
    private(set) var isCommandPending = false
    private(set) var commandError: String?
    private(set) var transportError: String?

    @ObservationIgnored var onListening: (@MainActor ([CompanionListeningUpdate]) -> Void)?
    @ObservationIgnored var onFeeds: (@MainActor ([URL]) -> Void)?
    @ObservationIgnored var onCommand: (@MainActor (CompanionCommand) async -> CompanionReply)?
    @ObservationIgnored var onActivated: (@MainActor () -> Void)?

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

    func transferFeeds(_ feeds: [URL]) {
        for start in stride(from: 0, to: feeds.count, by: 40) {
            transfer(.feeds(Array(feeds[start..<min(start + 40, feeds.count)])))
        }
    }

    private func transfer(_ packet: CompanionPacket) {
        guard let connectivity, canDeliver else { return }
        do {
            connectivity.transferUserInfo(["packet": try JSONEncoder().encode(packet)])
        } catch {
            transportError = error.localizedDescription
        }
    }

    func play() async { await send(.play) }
    func pause() async { await send(.pause) }
    func skip(_ seconds: TimeInterval) async { await send(.skip(seconds)) }
    func select(_ id: EpisodeID) async { await send(.select(id)) }
    func setRate(_ rate: Double) async { await send(.setRate(rate)) }
    func takeOverIfIdle(_ id: EpisodeID, at position: TimeInterval) async {
        await send(.takeOverIfIdle(id, position))
    }

    private func send(_ command: CompanionCommand) async {
        #if DEBUG
        if testFixtureEnabled {
            guard let current = remote else {
                commandError = "iPhone is not reachable. Open PodKnot on iPhone to use the remote."
                return
            }
            let reply = CompanionFixtureCommands.apply(command, to: current)
            commandError = reply.error
            if reply.error == nil { remote = reply.snapshot }
            return
        }
        #endif
        guard let connectivity, connectivity.activationState == .activated, connectivity.isReachable else {
            commandError = "iPhone is not reachable. Open PodKnot on iPhone to use the remote."
            isReachable = false
            return
        }
        guard !isCommandPending else { return }
        isCommandPending = true
        commandError = nil
        defer { isCommandPending = false }
        do {
            let payload = try JSONEncoder().encode(command)
            let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                connectivity.sendMessage(["command": payload], replyHandler: {
                    continuation.resume(returning: $0["reply"] as? Data)
                }, errorHandler: {
                    continuation.resume(throwing: $0)
                })
            }
            guard let data = reply else {
                commandError = "iPhone returned an invalid response."
                return
            }
            let acknowledgement = try JSONDecoder().decode(CompanionReply.self, from: data)
            commandError = acknowledgement.error
            if acknowledgement.error == nil { remote = acknowledgement.snapshot }
        } catch {
            commandError = error.localizedDescription
            updateReachability()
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
        if deliverable && !wasDeliverable { onActivated?() }
    }
    #endif

    fileprivate func updateReachability() {
        let wasReachable = isReachable
        isReachable = connectivity?.activationState == .activated && connectivity?.isReachable == true
        if isReachable && !wasReachable { onActivated?() }
    }

    fileprivate func activated(error: Error?) {
        transportError = error?.localizedDescription
        let wasReachable = isReachable
        updateReachability()
        guard error == nil else { return }
        wasDeliverable = canDeliver
        if let data = connectivity?.receivedApplicationContext["packet"] as? Data { receive(data) }
        if !isReachable || wasReachable { onActivated?() }
    }

    fileprivate func receive(_ data: Data) {
        do {
            switch try JSONDecoder().decode(CompanionPacket.self, from: data) {
            case .remote(let snapshot): remote = snapshot
            case .listening(let updates): onListening?(updates)
            case .feeds(let urls): onFeeds?(urls)
            }
        } catch { transportError = error.localizedDescription }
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
        var episodeID = current.episodeID
        var title = current.title
        var podcastTitle = current.podcastTitle
        var position = current.position
        var duration = current.duration
        var playing = current.isPlaying
        var rate = current.rate
        switch command {
        case .play:
            guard episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            playing = true
        case .pause:
            guard episodeID != nil else { return .init(snapshot: current, error: "No episode selected.") }
            playing = false
        case .skip(let seconds):
            guard episodeID != nil, seconds.isFinite, seconds != 0 else {
                return .init(snapshot: current, error: "Nothing is available to skip.")
            }
            position = max(0, min(current.position + seconds, duration ?? .greatestFiniteMagnitude))
        case .select(let id):
            guard let item = current.queue.first(where: { $0.episodeID == id }) else {
                return .init(snapshot: current, error: "Episode is not in the iPhone library.")
            }
            episodeID = id
            title = item.title
            podcastTitle = item.podcastTitle
            duration = nil
            position = 0
            playing = true
        case .takeOverIfIdle(let id, let start):
            guard !playing else { return .init(snapshot: current, error: nil) }
            guard start.isFinite, start >= 0 else {
                return .init(snapshot: current, error: "Invalid playback position.")
            }
            guard let item = current.queue.first(where: { $0.episodeID == id }) else {
                return .init(snapshot: current, error: "Episode is not in the iPhone library.")
            }
            episodeID = id
            title = item.title
            podcastTitle = item.podcastTitle
            duration = nil
            position = start
            playing = true
        case .setRate(let requested):
            guard CompanionPlaybackRate.isValid(requested) else {
                return .init(snapshot: current, error: "Unsupported playback speed.")
            }
            rate = requested
        }
        return CompanionReply(
            snapshot: CompanionRemoteSnapshot(
                episodeID: episodeID, title: title, podcastTitle: podcastTitle,
                artworkURL: current.artworkURL,
                position: position, duration: duration, isPlaying: playing, queue: current.queue,
                rate: rate
            ),
            error: nil
        )
    }
}
#endif
