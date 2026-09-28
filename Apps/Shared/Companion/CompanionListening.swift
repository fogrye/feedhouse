import Foundation
import PodKnotCore

struct CompanionListeningUpdate: Codable, Equatable, Sendable {
    let episodeID: EpisodeID
    let state: ListeningState
}

/// A checkpoint is a replacement of the resume cursor, not a high-water mark.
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
        let samePass = incoming.passID == local.passID
        let passID = samePass ? incoming.passID : local.passID
        return ListeningState(
            passID: passID, passStartedAt: local.passStartedAt ?? incoming.passStartedAt,
            position: incoming.position, furthestPosition: max(local.furthestPosition, incoming.furthestPosition),
            isPlayed: incoming.isPlayed, completedAt: incoming.completedAt,
            updatedAt: receivedAt,
            lastLocalSeekAt: maxDate(local.lastLocalSeekAt, incoming.lastLocalSeekAt),
            lastLocalExplicitAt: maxDate(local.lastLocalExplicitAt, incoming.lastLocalExplicitAt)
        )
    }

    private static func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (nil, let date), (let date, nil): date
        case (let lhs?, let rhs?): max(lhs, rhs)
        }
    }
}
