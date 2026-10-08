import CryptoKit
import Foundation

public enum ListeningAction: String, Codable, Sendable {
    case new
    case play
    case other
}

/// Normalized wire evidence. A nil playback field is absent, not an explicit zero.
/// responseServerTime is the original envelope/HTTP server clock, never hydration time.
public struct ListeningEvent: Codable, Equatable, Sendable {
    public let fingerprint: String
    public let timestamp: Date?
    public let responseServerTime: Date?
    public let device: String?
    public let action: ListeningAction
    public let position: TimeInterval?
    public let started: TimeInterval?
    public let total: TimeInterval?
    public let resetEligible: Bool

    public init(
        fingerprint: String,
        timestamp: Date?,
        responseServerTime: Date?,
        device: String? = nil,
        action: ListeningAction,
        position: TimeInterval? = nil,
        started: TimeInterval? = nil,
        total: TimeInterval? = nil,
        resetEligible: Bool = true
    ) {
        self.fingerprint = fingerprint
        self.timestamp = timestamp
        self.responseServerTime = responseServerTime
        self.device = device
        self.action = action
        self.position = position
        self.started = started
        self.total = total
        self.resetEligible = resetEligible
    }
}

public struct RemoteListeningHead: Codable, Equatable, Sendable {
    public let timestamp: Date?
    public let fingerprint: String
    public let action: ListeningAction

    public init(timestamp: Date?, fingerprint: String, action: ListeningAction) {
        self.timestamp = timestamp
        self.fingerprint = fingerprint
        self.action = action
    }
}

public struct ListeningReduction: Equatable, Sendable {
    public let state: ListeningState
    public let head: RemoteListeningHead?
    public let didApply: Bool
    public let didStartPass: Bool

    public init(state: ListeningState, head: RemoteListeningHead?, didApply: Bool, didStartPass: Bool) {
        self.state = state
        self.head = head
        self.didApply = didApply
        self.didStartPass = didStartPass
    }
}

public enum ListeningRules {
    public static func beginPass(_ state: ListeningState, passID: UUID, at date: Date) -> ListeningState {
        ListeningState(passID: passID, passStartedAt: date, updatedAt: date, lastLocalExplicitAt: date)
    }

    public static func setPlayed(
        _ state: ListeningState,
        isPlayed: Bool,
        at date: Date,
        newPassID: UUID? = nil
    ) -> ListeningState {
        if !isPlayed {
            return beginPass(state, passID: newPassID ?? UUID(), at: date)
        }
        return ListeningState(
            passID: state.passID, passStartedAt: state.passStartedAt,
            position: state.position, furthestPosition: state.furthestPosition,
            isPlayed: true, completedAt: date, updatedAt: date,
            lastLocalSeekAt: state.lastLocalSeekAt, lastLocalExplicitAt: date
        )
    }

    /// Ordinary engine samples never rewind canonical resume. Actual end is semantic,
    /// including when neither RSS nor the engine supplies a usable duration.
    public static func checkpoint(
        _ state: ListeningState,
        position: TimeInterval,
        duration: TimeInterval?,
        at date: Date,
        ended: Bool = false
    ) -> ListeningState {
        let sample = ProgressRules.clampedPosition(position, duration: duration)
        let furthest = max(state.furthestPosition, sample)
        let played = state.isPlayed || ended || ProgressRules.isComplete(position: sample, duration: duration)
        return ListeningState(
            passID: state.passID, passStartedAt: state.passStartedAt,
            position: max(ProgressRules.clampedPosition(state.position, duration: duration), sample),
            furthestPosition: furthest,
            isPlayed: played, completedAt: played ? (state.completedAt ?? date) : nil,
            updatedAt: maxDate(state.updatedAt, date),
            lastLocalSeekAt: state.lastLocalSeekAt, lastLocalExplicitAt: state.lastLocalExplicitAt
        )
    }

    /// A successful user seek is the only same-pass local mutation allowed to lower resume.
    public static func seek(
        _ state: ListeningState,
        position: TimeInterval,
        duration: TimeInterval?,
        at date: Date
    ) -> ListeningState {
        let sample = ProgressRules.clampedPosition(position, duration: duration)
        return ListeningState(
            passID: state.passID, passStartedAt: state.passStartedAt,
            position: sample, furthestPosition: max(state.furthestPosition, sample),
            isPlayed: state.isPlayed, completedAt: state.completedAt,
            updatedAt: maxDate(state.updatedAt, date), lastLocalSeekAt: date,
            lastLocalExplicitAt: state.lastLocalExplicitAt
        )
    }

    /// Apply only validated listening evidence. A caller holds a playing episode's pass
    /// change in its durable inbox until the playback boundary; the reducer is pure.
    public static func remote(
        _ state: ListeningState,
        event: ListeningEvent,
        head: RemoteListeningHead?
    ) -> ListeningReduction {
        let unchanged = ListeningReduction(state: state, head: head, didApply: false, didStartPass: false)
        guard event.action != .other,
              validPlayback(event.position), validPlayback(event.started),
              event.total == nil || (ProgressRules.hasKnownDuration(event.total) && validPlayback(event.total)),
              event.timestamp?.timeIntervalSince1970.isFinite != false,
              event.responseServerTime?.timeIntervalSince1970.isFinite != false,
              head?.fingerprint != event.fingerprint else { return unchanged }
        if let boundary = state.passStartedAt, let time = event.timestamp, time < boundary {
            return unchanged
        }
        let time = event.timestamp
        let trustedTime = time.flatMap { candidate -> Date? in
            guard let serverTime = event.responseServerTime,
                  candidate <= serverTime.addingTimeInterval(300) else { return nil }
            return candidate
        }
        let newer = trustedTime.map { candidate in
            candidate > (state.updatedAt ?? .distantPast) &&
            candidate > (state.passStartedAt ?? .distantPast) &&
            candidate > (head?.timestamp ?? .distantPast)
        } ?? false
        let position = event.position == -1 ? nil : event.position
        let started = event.started == -1 ? nil : event.started
        let reset = event.action == .new || event.action == .play && position == 0 ||
            event.action == .play && state.isPlayed && started == 0 &&
            position.map { !ProgressRules.isComplete(position: $0, duration: event.total) } == true
        let passChange = event.resetEligible && newer && reset
        let nextHead: RemoteListeningHead?
        if let trustedTime, trustedTime > (head?.timestamp ?? .distantPast) ||
            trustedTime == head?.timestamp && event.fingerprint > (head?.fingerprint ?? "") {
            nextHead = RemoteListeningHead(timestamp: trustedTime, fingerprint: event.fingerprint, action: event.action)
        } else {
            nextHead = head
        }
        let next: ListeningState
        if passChange {
            let restartPosition = event.action == .new ? 0 : position ?? 0
            let completed = ProgressRules.isComplete(position: restartPosition, duration: event.total)
            next = ListeningState(
                passID: passID(for: event.fingerprint), passStartedAt: trustedTime,
                position: restartPosition, furthestPosition: restartPosition,
                isPlayed: completed, completedAt: completed ? trustedTime : nil,
                updatedAt: trustedTime
            )
        } else {
            // A `new` is a boundary, never an additive playback checkpoint.
            guard event.action == .play else {
                return ListeningReduction(state: state, head: nextHead, didApply: false, didStartPass: false)
            }
            let sample = position ?? 0
            let furthest = max(state.furthestPosition, sample)
            let completion = position.map {
                ProgressRules.isComplete(position: $0, duration: event.total)
            } ?? false
            let protectsExplicit = trustedTime.map { $0 <= (state.lastLocalExplicitAt ?? .distantPast) } ??
                (state.lastLocalExplicitAt != nil)
            let played = state.isPlayed || completion && !protectsExplicit
            let protectsSeek = trustedTime.map { $0 <= (state.lastLocalSeekAt ?? .distantPast) } ??
                (state.lastLocalSeekAt != nil)
            next = ListeningState(
                passID: state.passID, passStartedAt: state.passStartedAt,
                position: protectsSeek ? state.position : max(state.position, sample),
                furthestPosition: furthest, isPlayed: played,
                completedAt: played ? state.completedAt ?? (completion ? trustedTime : nil) : nil,
                updatedAt: maxDate(state.updatedAt, trustedTime),
                lastLocalSeekAt: state.lastLocalSeekAt,
                lastLocalExplicitAt: state.lastLocalExplicitAt
            )
        }
        return ListeningReduction(state: next, head: nextHead, didApply: next != state, didStartPass: passChange)
    }

    /// Reduce an unordered server response in stable, timestamp-aware order.
    public static func remote(
        _ state: ListeningState,
        events: [ListeningEvent],
        head: RemoteListeningHead?
    ) -> ListeningReduction {
        var current = state
        var latestHead = head
        var applied = false
        var started = false
        for event in events.sorted(by: remoteEventPrecedes) {
            let result = remote(current, event: event, head: latestHead)
            current = result.state
            latestHead = result.head
            applied = applied || result.didApply
            started = started || result.didStartPass
        }
        return ListeningReduction(state: current, head: latestHead, didApply: applied, didStartPass: started)
    }

    public static func remoteEventPrecedes(_ lhs: ListeningEvent, _ rhs: ListeningEvent) -> Bool {
        if lhs.timestamp != rhs.timestamp { return (lhs.timestamp ?? .distantPast) < (rhs.timestamp ?? .distantPast) }
        func priority(_ event: ListeningEvent) -> Int {
            if event.action == .new || event.action == .play && event.position == 0 { return 0 }
            if let position = event.position, ProgressRules.isComplete(position: position, duration: event.total) { return 2 }
            return 1
        }
        if priority(lhs) != priority(rhs) { return priority(lhs) < priority(rhs) }
        if priority(lhs) == 1 && lhs.position != rhs.position {
            return (lhs.position ?? -.infinity) < (rhs.position ?? -.infinity)
        }
        return lhs.fingerprint < rhs.fingerprint
    }

    private static func validPlayback(_ value: TimeInterval?) -> Bool {
        guard let value else { return true }
        return value.isFinite && (value == -1 || value >= 0 && value <= 9_007_199_254_740_991)
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return max(lhs, rhs)
    }

    private static func passID(for fingerprint: String) -> UUID {
        let digest = SHA256.hash(data: Data(fingerprint.utf8))
        return digest.withUnsafeBytes { bytes in
            UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
        }
    }
}
