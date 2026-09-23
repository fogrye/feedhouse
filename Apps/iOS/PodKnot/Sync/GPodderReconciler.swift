import Foundation
import PodKnotCore

enum GPodderReconciler {
    static func latestServerActions(_ actions: [GPodderEpisodeAction]) -> [GPodderEpisodeAction] {
        var latestByIdentity: [String: GPodderEpisodeAction] = [:]
        for action in actions where action.action == "play" || action.action == "new" {
            let key = identity(for: action)
            if let existing = latestByIdentity[key], !isEarlier(existing, action) { continue }
            latestByIdentity[key] = action
        }
        return latestByIdentity.keys.sorted().compactMap { latestByIdentity[$0] }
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

    private static func isEarlier(_ lhs: GPodderEpisodeAction, _ rhs: GPodderEpisodeAction) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
        if isComplete(lhs) != isComplete(rhs) { return !isComplete(lhs) }
        if position(of: lhs) != position(of: rhs) { return position(of: lhs) < position(of: rhs) }
        return stableIdentifier(for: lhs) > stableIdentifier(for: rhs)
    }

    private static func isComplete(_ action: GPodderEpisodeAction) -> Bool {
        guard action.action == "play", let total = action.total, total > 0 else { return false }
        return TimeInterval(action.position ?? 0) >= TimeInterval(total)
            || ProgressRules.isComplete(position: TimeInterval(action.position ?? 0), duration: TimeInterval(total))
    }

    private static func position(of action: GPodderEpisodeAction) -> Int { action.position ?? 0 }

    private static func stableIdentifier(for action: GPodderEpisodeAction) -> String {
        [action.podcast, action.guid ?? "", action.episode, action.action,
         String(action.position ?? 0), String(action.started ?? 0), String(action.total ?? 0),
         action.device ?? ""].joined(separator: "\u{1F}")
    }
}
