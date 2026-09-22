import Foundation
import PodKnotCore

struct GPodderActionReconciliation: Equatable, Sendable {
    let remoteActions: [GPodderEpisodeAction]
    let acknowledgedLocalActions: [GPodderPendingEpisodeAction]
    let supersededLocalActions: [GPodderPendingEpisodeAction]
}

enum GPodderReconciler {
    enum ActionDomain: String {
        case playback
        case download
    }

    static func domain(for action: GPodderEpisodeAction) -> ActionDomain? {
        switch action.action {
        case "play", "new": .playback
        case "download", "delete": .download
        default: nil
        }
    }

    static func domainIdentity(for action: GPodderEpisodeAction) -> String {
        "\(identity(for: action))\u{1F}\(domain(for: action)?.rawValue ?? action.action)"
    }

    static func reconcile(
        remoteActions: [GPodderEpisodeAction],
        pendingActions: [GPodderPendingEpisodeAction],
        stagedActions: [GPodderEpisodeAction] = [],
        deviceID: String
    ) -> GPodderActionReconciliation {
        let pendingActions = pendingActions.filter { domain(for: $0.action) != nil }
        let stagedActions = stagedActions.filter { domain(for: $0) != nil }
        let remoteByIdentity = Dictionary(
            grouping: remoteActions.filter { remote in
                guard let remoteDomain = domain(for: remote) else { return false }
                return !stagedActions.contains {
                    domain(for: $0) == remoteDomain && matchesEpisode($0, remote)
                }
            },
            by: domainIdentity
        )
        var remoteToApply: [GPodderEpisodeAction] = []
        var acknowledgements: [GPodderPendingEpisodeAction] = []
        var superseded: [GPodderPendingEpisodeAction] = []

        for identity in remoteByIdentity.keys.sorted() {
            guard let candidates = remoteByIdentity[identity],
                  let remote = candidates.sorted(by: precedes).first,
                  let remoteDomain = domain(for: remote)
            else {
                continue
            }
            guard let pending = pendingActions
                .filter({ domain(for: $0.action) == remoteDomain && matchesEpisode($0.action, remote) })
                .max(by: { $0.generation < $1.generation })
            else {
                if isPlaybackAction(remote) { remoteToApply.append(remote) }
                continue
            }

            let acknowledgement = candidates.first {
                acknowledges($0, pending: pending, deviceID: deviceID)
            }
            if remote.timestamp > pending.action.timestamp {
                if isPlaybackAction(remote) { remoteToApply.append(remote) }
                if acknowledgement == nil {
                    superseded.append(pending)
                }
            }
            if acknowledgement != nil {
                acknowledgements.append(pending)
            }
        }

        return GPodderActionReconciliation(
            remoteActions: remoteToApply,
            acknowledgedLocalActions: acknowledgements,
            supersededLocalActions: superseded
        )
    }

    static func identity(for action: GPodderEpisodeAction) -> String {
        let podcast = normalizedPodcast(for: action)
        if let guid = guid(for: action) {
            return "podcast\u{1F}\(podcast)\u{1F}\(guid)"
        }
        return "episode\u{1F}\(podcast)\u{1F}\(enclosureURL(for: action) ?? action.episode)"
    }

    private static func isPlaybackAction(_ action: GPodderEpisodeAction) -> Bool {
        domain(for: action) == .playback
    }

    private static func matchesEpisode(_ lhs: GPodderEpisodeAction, _ rhs: GPodderEpisodeAction) -> Bool {
        guard normalizedPodcast(for: lhs) == normalizedPodcast(for: rhs) else {
            return false
        }
        if let lhsGUID = guid(for: lhs),
           let rhsGUID = guid(for: rhs),
           lhsGUID == rhsGUID {
            return true
        }
        guard let lhsEnclosureURL = enclosureURL(for: lhs),
              let rhsEnclosureURL = enclosureURL(for: rhs)
        else {
            return false
        }
        return lhsEnclosureURL == rhsEnclosureURL
    }

    private static func normalizedPodcast(for action: GPodderEpisodeAction) -> String {
        FeedURLNormalizer.normalize(action.podcast)?.absoluteString ?? action.podcast
    }

    private static func guid(for action: GPodderEpisodeAction) -> String? {
        guard let guid = action.guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty else {
            return nil
        }
        return guid
    }

    private static func enclosureURL(for action: GPodderEpisodeAction) -> String? {
        URL(string: action.episode)?.absoluteString
    }

    private static func acknowledges(
        _ remote: GPodderEpisodeAction,
        pending: GPodderPendingEpisodeAction,
        deviceID: String
    ) -> Bool {
        guard matchesEpisode(remote, pending.action),
              remote.timestamp == pending.action.timestamp,
              remote.device.map({ $0 == deviceID }) ?? true
        else {
            return false
        }
        if pending.action.action == "new", remote.action == "play" {
            guard remote.position == 0 else { return false }
        } else {
            guard remote.action == pending.action.action else { return false }
        }
        guard remote.action == "play" else { return true }
        return remote.position == (pending.action.action == "new" ? 0 : pending.action.position)
            && remote.started == pending.action.started
            && remote.total == pending.action.total
    }

    private static func precedes(_ lhs: GPodderEpisodeAction, _ rhs: GPodderEpisodeAction) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        if isComplete(lhs) != isComplete(rhs) {
            return isComplete(lhs)
        }
        if position(of: lhs) != position(of: rhs) {
            return position(of: lhs) > position(of: rhs)
        }
        return stableIdentifier(for: lhs) < stableIdentifier(for: rhs)
    }

    private static func isComplete(_ action: GPodderEpisodeAction) -> Bool {
        guard action.action == "play",
              let total = action.total,
              total > 0
        else {
            return false
        }
        let position = TimeInterval(action.position ?? 0)
        let duration = TimeInterval(total)
        return position >= duration || ProgressRules.isComplete(position: position, duration: duration)
    }

    private static func position(of action: GPodderEpisodeAction) -> Int {
        action.position ?? 0
    }

    private static func stableIdentifier(for action: GPodderEpisodeAction) -> String {
        [
            action.podcast,
            action.guid ?? "",
            action.episode,
            action.action,
            String(action.position ?? 0),
            String(action.started ?? 0),
            String(action.total ?? 0),
            action.device ?? ""
        ].joined(separator: "\u{1F}")
    }
}
