import FeedHouseCore
import Foundation

/// Reads of a group's membership for the group screens. A group may list podcasts the listener no longer follows,
/// so screens always go through the followed podcasts.
enum GroupMembers {
    /// The group's followed podcasts, in the group's podcast order.
    static func followed(in group: PodcastGroup, podcasts: [StoredPodcast]) -> [StoredPodcast] {
        let byGUID = Dictionary(podcasts.map { ($0.podcastGUID, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return group.podcastGUIDs.compactMap { guid in
            guard seen.insert(guid).inserted else { return nil }
            return byGUID[guid]
        }
    }

    /// `guids` with the followed ones reordered to `reordered`; unfollowed GUIDs keep their place.
    static func replacingFollowed(in guids: [String], with reordered: [String]) -> [String] {
        let followed = Set(reordered)
        var seen = Set<String>()
        var next = reordered.makeIterator()
        return guids.compactMap { guid in
            guard seen.insert(guid).inserted else { return nil }
            return followed.contains(guid) ? next.next() : guid
        }
    }
}

/// Wording for the group screens that `GroupFormat` doesn't cover.
enum GroupSettingsFormat {
    static let maximumLengthOptions: [TimeInterval] = [15, 30, 45, 60, 90, 120].map { $0 * 60 }
    static let keepLatestOptions = [1, 2, 3, 5, 10]

    /// "1 podcast", "3 podcasts".
    static func podcastCount(_ count: Int) -> String {
        "\(count) podcast\(count == 1 ? "" : "s")"
    }

    /// "Any length", "60 min", "2 h".
    static func maximumLength(_ interval: TimeInterval?) -> String {
        guard let interval else { return "Any length" }
        let minutes = Int((interval / 60).rounded())
        return minutes >= 120 && minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes) min"
    }

    static func publishedWithin(_ within: GroupPublishedWithin) -> String {
        switch within {
        case .anyTime: "Any time"
        case .pastDay: "Past day"
        case .pastWeek: "Past week"
        case .pastMonth: "Past month"
        case .pastThreeMonths: "Past 3 months"
        }
    }

    /// "All", "Latest only", "Latest 3": how many of a podcast's newest episodes can play.
    static func perPodcast(_ limit: Int?) -> String {
        switch limit {
        case nil: "All"
        case 1?: "Latest only"
        case let count?: "Latest \(count)"
        }
    }

    /// "Off", or e.g. "Latest only · Under 60 min · Past week · No trailers".
    static func filterSummary(_ filters: GroupEpisodeFilters) -> String {
        guard filters.isActive else { return "Off" }
        var parts: [String] = []
        if let limit = filters.perPodcastLimit { parts.append(perPodcast(limit)) }
        if let limit = filters.maximumLength { parts.append("Under \(maximumLength(limit))") }
        if filters.publishedWithin != .anyTime { parts.append(publishedWithin(filters.publishedWithin)) }
        if filters.skipsTrailersAndBonus { parts.append("No trailers") }
        return parts.joined(separator: " · ")
    }

    /// "Default" while the group has no override, otherwise "Off" or "Latest 3".
    static func downloadsSummary(_ settings: GroupDownloadSettings?) -> String {
        guard let settings else { return "Default" }
        return settings.autoDownload ? "Latest \(settings.keepLatest)" : "Off"
    }

    /// "Latest 3 per podcast".
    static func keepLatest(_ count: Int) -> String {
        "Latest \(count) per podcast"
    }

    static func podcastOrder(_ group: PodcastGroup) -> String {
        group.hasCustomPodcastOrder ? "Custom" : "As added"
    }
}
