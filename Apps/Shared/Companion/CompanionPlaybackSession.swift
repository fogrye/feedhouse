import Foundation
import FeedHouseCore

/// The playback session the iPhone and the Watch share: the episode playing or paused, and Up Next after it.
/// Each device keeps a copy (`CompanionSessionReplica`) and sends it on every change; the copy the listener used
/// last wins, and a device adopts the other's only while its own player isn't playing. Progress isn't part of
/// it: each episode's listening state merges on its own (`CompanionListeningRules`), and a session carries the
/// sender's state of its episode so the receiver resumes where the sender is.
struct CompanionPlaybackSession: Codable, Equatable, Sendable {
    var episodeID: EpisodeID?
    var queue: [EpisodeID]
    /// When the listener changed the session, or played or paused it, on the device that sent it.
    var changedAt: Date
    /// The sender's listening state of `episodeID` when it sent the session.
    var listening: ListeningState?
}

enum CompanionSessionRules {
    /// Up Next after the listener changed it on a device that holds only some of its episodes: the device's own
    /// order of the episodes it holds, with each one it doesn't hold kept right after the episode it followed
    /// (first when none did). An episode the device holds and dropped stays dropped.
    static func mergedQueue(
        canonical: [EpisodeID], local: [EpisodeID], holds: (EpisodeID) -> Bool
    ) -> [EpisodeID] {
        var merged = local
        var insertion = 0
        for id in canonical {
            if holds(id) {
                if let index = merged.firstIndex(of: id) { insertion = index + 1 }
            } else if !merged.contains(id) {
                merged.insert(id, at: insertion)
                insertion += 1
            }
        }
        return merged
    }
}

/// One device's copy of the shared session. `observe` turns a change the listener made on this device into a
/// newer session to send; `adopted` records the other device's session once this device applied it, so applying
/// it isn't taken for a change made here and sent back.
@MainActor
final class CompanionSessionReplica {
    /// The current episode and Up Next as this device's player holds them.
    struct Local: Equatable {
        let episodeID: EpisodeID?
        let queue: [EpisodeID]

        init(episodeID: EpisodeID?, queue: [EpisodeID]) {
            self.episodeID = episodeID
            self.queue = QueueState(current: episodeID, upcoming: queue).upcoming
        }
    }

    private(set) var session: CompanionPlaybackSession?
    /// What this device held at the last observation or adoption; nil until the first one after launch.
    private var observed: Local?
    private let defaultsKey: String?
    private let initialChangedAt: Date

    /// `initialChangedAt` dates the first session a device makes from its own state: the iPhone's is now, so a
    /// Watch without a session takes it; the Watch's is the distant past, so it never overrides the iPhone's.
    /// Without a `defaultsKey` the copy lives only in memory (UI fixtures).
    init(defaultsKey: String?, initialChangedAt: Date) {
        self.defaultsKey = defaultsKey
        self.initialChangedAt = initialChangedAt
        if let defaultsKey, let data = UserDefaults.standard.data(forKey: defaultsKey) {
            session = try? JSONDecoder().decode(CompanionPlaybackSession.self, from: data)
        }
    }

    /// Whether `incoming` was used after this device's session.
    func isNewer(_ incoming: CompanionPlaybackSession) -> Bool {
        incoming.changedAt > (session?.changedAt ?? .distantPast)
    }

    /// Whether `incoming` is the iPhone starting to play after this device last used the session: newer than this
    /// device's copy and carried by the latest iPhone snapshot (`remote`; one a newer snapshot replaced is judged
    /// by that one), which reports the iPhone playing. The device used last wins, so the Watch then gives way: it
    /// stops if it plays, and the iPhone is its route again whatever Play On chose. A copy this device's own use
    /// outdates doesn't count, nor does an iPhone that only paused, reordered Up Next or has yet to start.
    func isPlayedByPhone(_ incoming: CompanionPlaybackSession, remote: CompanionRemoteSnapshot?) -> Bool {
        isNewer(incoming) && remote?.isPlaying == true && remote?.session?.changedAt == incoming.changedAt
    }

    /// Records what this device holds now. `used` is true when its player just started or stopped. Returns the
    /// session to send when the listener changed the episode or Up Next here or used the player; nil otherwise.
    /// The first observation after launch only sets the baseline.
    func observe(
        _ local: Local, used: Bool, holds: (EpisodeID) -> Bool, at date: Date = Date()
    ) -> CompanionPlaybackSession? {
        guard let session else {
            observed = local
            let first = CompanionPlaybackSession(
                episodeID: local.episodeID, queue: local.queue, changedAt: used ? date : initialChangedAt
            )
            store(first)
            return used ? first : nil
        }
        let previous = observed
        observed = local
        guard previous != nil, previous != local || used else { return nil }
        let episodeID = local.episodeID ?? session.episodeID
        let queue = CompanionSessionRules.mergedQueue(canonical: session.queue, local: local.queue, holds: holds)
        let next = CompanionPlaybackSession(
            episodeID: episodeID,
            queue: QueueState(current: episodeID, upcoming: queue).upcoming,
            // Strictly newer than what this device holds, even with the other device's clock ahead.
            changedAt: max(date, session.changedAt.addingTimeInterval(0.001))
        )
        store(next)
        return next
    }

    /// Records the other device's session after this device applied what it could of it; `local` is what this
    /// device holds now.
    func adopted(_ incoming: CompanionPlaybackSession, local: Local) {
        var adopted = incoming
        adopted.listening = nil
        observed = local
        store(adopted)
    }

    private func store(_ session: CompanionPlaybackSession) {
        self.session = session
        guard let defaultsKey, let data = try? JSONEncoder().encode(session) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}
