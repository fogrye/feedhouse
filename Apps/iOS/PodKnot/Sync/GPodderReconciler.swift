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
        let fingerprintInput = [
            identity(for: wire), enclosureURL(for: wire) ?? wire.episode,
            guid(for: wire) ?? "<absent>", wire.device ?? "<absent>",
            wire.action, wire.timestamp.map(String.init) ?? "<absent>",
            wire.position.map(String.init) ?? "<absent>",
            wire.started.map(String.init) ?? "<absent>",
            wire.total.map(String.init) ?? "<absent>"
        ].joined(separator: "\u{1F}")
        let digest = SHA256.hash(data: Data(fingerprintInput.utf8))
        let fingerprint = digest.map { String(format: "%02x", $0) }.joined()
        return ListeningEvent(
            fingerprint: fingerprint, timestamp: timestamp, responseServerTime: responseServerTime,
            device: wire.device, action: action,
            position: wire.position.map(TimeInterval.init),
            started: wire.started.map(TimeInterval.init),
            total: wire.total.map(TimeInterval.init),
            resetEligible: timestamp.map { time in
                responseServerTime.map { time <= $0.addingTimeInterval(300) } ?? false
            } ?? false
        )
    }


    static func identity(for action: GPodderEpisodeAction) -> String {
        let podcast = normalizedPodcast(for: action)
        if let guid = guid(for: action) {
            return "podcast\u{1F}\(podcast)\u{1F}\(guid)"
        }
        return "episode\u{1F}\(podcast)\u{1F}\(enclosureURL(for: action) ?? action.episode)"
    }

    private static func normalizedPodcast(for action: GPodderEpisodeAction) -> String {
        let normalized = FeedURLNormalizer.normalize(action.podcast)?.absoluteString ?? action.podcast
        return normalized.hasSuffix("/") ? String(normalized.dropLast()) : normalized
    }

    private static func guid(for action: GPodderEpisodeAction) -> String? {
        guard let guid = action.guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty else {
            return nil
        }
        return guid
    }

    private static func enclosureURL(for action: GPodderEpisodeAction) -> String? {
        FeedURLNormalizer.normalize(action.episode)?.absoluteString
    }

}
