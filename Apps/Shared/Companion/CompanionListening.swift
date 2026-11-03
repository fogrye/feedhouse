import Foundation
import FeedHouseCore

struct CompanionListeningUpdate: Codable, Equatable, Sendable {
    let episodeID: EpisodeID
    let state: ListeningState
}

/// A checkpoint is a replacement of the resume cursor, not a high-water mark, but only from a device that knew
/// where this one was: a lower position counts when the sender had reached this cursor (its furthest is at or past
/// it) or sought after this state was saved. A device holding an older copy (a Watch that missed the iPhone's
/// updates and played on from there) would otherwise move the cursor back to where its copy stopped.
/// Furthest progress is retained independently for the current listening pass.
enum CompanionListeningRules {
    static func merge(local: ListeningState, incoming: ListeningState) -> ListeningState? {
        guard let receivedAt = incoming.updatedAt, receivedAt.timeIntervalSince1970.isFinite,
              abs(receivedAt.timeIntervalSince1970) < 10_000_000_000,
              incoming.position.isFinite, incoming.position >= 0,
              incoming.furthestPosition.isFinite, incoming.furthestPosition >= incoming.position,
              receivedAt > (local.updatedAt ?? .distantPast),
              receivedAt >= (local.passStartedAt ?? .distantPast) else { return nil }
        if incoming.passID != local.passID {
            if let started = incoming.passStartedAt {
                guard started.timeIntervalSince1970.isFinite,
                      started > (local.passStartedAt ?? .distantPast) else { return nil }
                return incoming
            }
            // Independently imported copies begin with different random pass IDs and
            // no pass boundary. A checkpoint in that initial pass is not a reset.
            guard local.passStartedAt == nil else { return nil }
        }
        return ListeningState(
            passID: local.passID, passStartedAt: local.passStartedAt ?? incoming.passStartedAt,
            position: resumePosition(local: local, incoming: incoming),
            furthestPosition: max(local.furthestPosition, incoming.furthestPosition),
            isPlayed: incoming.isPlayed, completedAt: incoming.completedAt,
            updatedAt: receivedAt,
            lastLocalSeekAt: [local.lastLocalSeekAt, incoming.lastLocalSeekAt].compactMap { $0 }.max(),
            lastLocalExplicitAt: [local.lastLocalExplicitAt, incoming.lastLocalExplicitAt].compactMap { $0 }.max()
        )
    }

    /// Where the sender of `incoming` should resume, given this device's `local` state of the same pass:
    /// `incoming`'s position, unless it is behind `local` only because the sender never saw `local`'s progress.
    static func resumePosition(local: ListeningState, incoming: ListeningState) -> TimeInterval {
        guard incoming.position < local.position,
              incoming.furthestPosition < local.position else { return incoming.position }
        let soughtSince = incoming.lastLocalSeekAt.map { $0 > (local.updatedAt ?? .distantPast) } ?? false
        return soughtSince ? incoming.position : local.position
    }
}

/// Listening updates from the paired device, kept in user defaults until the library accepts them.
@MainActor
final class CompanionListeningInbox {
    private let library: LibraryStore
    private let defaultsKey: String
    private let activeEpisode: @MainActor () -> EpisodeID?
    private let keepsMissingEpisodes: Bool
    private var pending: [CompanionListeningUpdate]
    private var isApplying = false

    /// The iPhone keeps an update for an episode it doesn't have yet: the watch's own feed refresh can get ahead
    /// of it. The watch drops one, since it holds only the iPhone's window and the catalog brings the state of
    /// any episode it adds.
    init(
        library: LibraryStore, defaultsKey: String, restoring: Bool, keepsMissingEpisodes: Bool,
        activeEpisode: @escaping @MainActor () -> EpisodeID?
    ) {
        self.library = library
        self.defaultsKey = defaultsKey
        self.keepsMissingEpisodes = keepsMissingEpisodes
        self.activeEpisode = activeEpisode
        let restored = restoring
            ? (UserDefaults.standard.data(forKey: defaultsKey))
                .flatMap { try? JSONDecoder().decode([CompanionListeningUpdate].self, from: $0) } ?? []
            : []
        pending = []
        pending = Self.newestPerEpisode(restored.filter(keeps))
        if restoring { persist() }
    }

    /// Drops updates that can never apply and keeps one per episode, so a backlog of paired-device transfers
    /// can't grow the stored inbox past what user defaults accept (watch build 2 aborted in `persist()`
    /// writing thousands of queued updates).
    func enqueue(_ updates: [CompanionListeningUpdate]) {
        let kept = updates.filter(keeps)
        guard !kept.isEmpty else { return }
        pending += kept
        // `apply` replaces the prefix it read, so entries only move while it isn't running.
        if !isApplying { pending = Self.newestPerEpisode(pending) }
        persist()
    }

    /// The merge refuses anything older than what it already applied, so each episode's newest update carries
    /// everything the older ones would; arrival order is otherwise kept.
    private static func newestPerEpisode(_ updates: [CompanionListeningUpdate]) -> [CompanionListeningUpdate] {
        var newest: [EpisodeID: Int] = [:]
        for (index, update) in updates.enumerated() {
            if let current = newest[update.episodeID],
               (updates[current].state.updatedAt ?? .distantPast) > (update.state.updatedAt ?? .distantPast) {
                continue
            }
            newest[update.episodeID] = index
        }
        let kept = Set(newest.values)
        return updates.enumerated().filter { kept.contains($0.offset) }.map(\.element)
    }

    func apply() async {
        guard !isApplying, !pending.isEmpty else { return }
        isApplying = true
        defer { isApplying = false }
        let count = pending.count
        var retained: [CompanionListeningUpdate] = []
        for update in pending.prefix(count) {
            do {
                let applied = try await library.applyCompanionListening(update, activeEpisode: activeEpisode)
                if !applied && keeps(update) { retained.append(update) }
            } catch { retained.append(update) }
        }
        pending = Self.newestPerEpisode(retained + Array(pending.dropFirst(count)))
        persist()
    }

    /// An update for a podcast this library doesn't follow can never apply.
    private func keeps(_ update: CompanionListeningUpdate) -> Bool {
        guard library.podcast(feedID: update.episodeID.feedID) != nil else { return false }
        return keepsMissingEpisodes || library.episode(id: update.episodeID) != nil
    }

    /// Sends the listening state of every episode, or of `only` those, to the paired device, 30 at a time.
    func export(to session: CompanionSession, only episodeIDs: Set<EpisodeID>? = nil) {
        let states = library.snapshot.episodes.compactMap { episode -> CompanionListeningUpdate? in
            guard episode.listening.updatedAt != nil, episodeIDs?.contains(episode.id) ?? true else { return nil }
            return .init(episodeID: episode.id, state: episode.listening)
        }
        for start in stride(from: 0, to: states.count, by: 30) {
            session.transferListening(Array(states[start..<min(start + 30, states.count)]))
        }
    }

    private func persist() {
        if pending.isEmpty { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        else { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: defaultsKey) }
    }
}
