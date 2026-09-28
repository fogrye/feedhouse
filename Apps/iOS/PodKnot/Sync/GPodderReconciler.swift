import CryptoKit
import Foundation
import PodKnotCore

enum GPodderReconciler {
    static func listeningEvent(
        for wire: GPodderEpisodeAction, responseServerTime: Date?
    ) -> ListeningEvent? {
        let action: ListeningAction
        switch wire.action {
        case "play": action = .play
        case "new": action = .new
        default: return nil
        }
        let timestamp = wire.timestamp.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return ListeningEvent(
            fingerprint: fingerprint(for: wire), timestamp: timestamp, responseServerTime: responseServerTime,
            device: wire.device, action: action,
            position: wire.position.map(TimeInterval.init),
            started: wire.started.map(TimeInterval.init),
            total: wire.total.map(TimeInterval.init),
            resetEligible: timestamp.map { time in
                responseServerTime.map { time <= $0.addingTimeInterval(300) } ?? false
            } ?? false
        )
    }
    // Inbox keys in existing stores hash the original wire spelling. Do not normalize
    // this identity: changing it would replay already-consumed events as new passes.
    static func fingerprint(for wire: GPodderEpisodeAction) -> String {
        let fields = [
            wire.podcast, wire.episode, wire.guid ?? "<absent>",
            wire.device ?? "<absent>", wire.action,
            wire.timestamp.map(String.init) ?? "<absent>",
            wire.position.map(String.init) ?? "<absent>",
            wire.started.map(String.init) ?? "<absent>",
            wire.total.map(String.init) ?? "<absent>"
        ].joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(fields.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

}
