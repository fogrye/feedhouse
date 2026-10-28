import FeedHouseCore
import Foundation

/// Wording for group screens. Durations are rounded to whole minutes and drop empty units ("1 h", never "1 h 0 m").
enum GroupFormat {
    /// "2 h 8 m", "48 m", "1 h".
    static func duration(_ interval: TimeInterval) -> String {
        let minutes = interval.isFinite ? max(0, Int((interval / 60).rounded())) : 0
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) m" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) m"
    }

    /// "3 ep" or "3 episodes".
    static func episodeCount(_ count: Int, long: Bool = false) -> String {
        long ? "\(count) episode\(count == 1 ? "" : "s")" : "\(count) ep"
    }

    /// "3 ep · 2 h 8 m"; the duration is left out when no length is known.
    static func summary(count: Int, duration: TimeInterval?, long: Bool = false) -> String {
        let counted = episodeCount(count, long: long)
        guard let duration, duration > 0 else { return counted }
        return "\(counted) · \(Self.duration(duration))"
    }

    /// "Tech News, then Interviews, then everything else"; with `.stop` it ends "…, then stop".
    static func planSentence(groupNames: [String], afterPlan: AfterPlan) -> String {
        guard !groupNames.isEmpty else { return "" }
        let parts = groupNames + [afterPlan == .stop ? "stop" : "everything else"]
        return parts.joined(separator: ", then ")
    }

    /// "Tech News is caught up", "A and B are caught up", "A, B and C are caught up".
    static func caughtUpSentence(groupNames: [String]) -> String {
        guard let last = groupNames.last else { return "" }
        guard groupNames.count > 1 else { return "\(last) is caught up" }
        return "\(groupNames.dropLast().joined(separator: ", ")) and \(last) are caught up"
    }

    /// "1st", "2nd", "3rd", "4th", "11th", "21st".
    static func ordinal(_ number: Int) -> String {
        let suffix: String
        switch (number % 100, number % 10) {
        case (11 ... 13, _): suffix = "th"
        case (_, 1): suffix = "st"
        case (_, 2): suffix = "nd"
        case (_, 3): suffix = "rd"
        default: suffix = "th"
        }
        return "\(number)\(suffix)"
    }

    static func label(_ order: GroupEpisodeOrder) -> String {
        switch order {
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        }
    }

    static func label(_ rotation: GroupRotation) -> String {
        switch rotation {
        case .onePerPodcast: "One per podcast"
        case .byReleaseDate: "By release date"
        case .podcastByPodcast: "Podcast by podcast"
        }
    }

    static func label(_ played: GroupPlayedEpisodes) -> String {
        switch played {
        case .skip: "Skip"
        case .include: "Include"
        }
    }
}
