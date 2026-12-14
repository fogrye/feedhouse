import FeedHouseCore
import Foundation
import Observation

/// A podcast's or group's statistics screen, pushed from the overview with the span shown there.
struct StatisticsDetailRoute: Hashable {
    let scope: StatisticsScope
    let period: StatisticsPeriod
    var offset = 0
}

/// What the detail header shows for a podcast or a group.
struct StatisticsDetailHeader: Equatable {
    let title: String
    let subtitle: String?
    let artwork: StatisticsArtwork
}

@MainActor @Observable
final class ListeningStatisticsViewModel {
    /// Picking another period goes back to the span ending today.
    var period: StatisticsPeriod {
        didSet { if period != oldValue { offset = 0 } }
    }
    /// 0 is the span ending today; −1 the one before it.
    private(set) var offset: Int

    init(period: StatisticsPeriod = .week, offset: Int = 0) {
        self.period = period
        self.offset = min(0, offset)
    }

    /// Pages to an earlier (−1) or later (+1) span; never past today's.
    func page(by step: Int) {
        offset = min(0, offset + step)
    }

    private struct CacheKey: Equatable {
        let revision: Int
        let period: StatisticsPeriod
        let offset: Int
        let scope: StatisticsScope
        let day: String
    }

    @ObservationIgnored private var cached: (key: CacheKey, report: ListeningStatisticsReport)?

    /// SwiftUI evaluates a screen's body several times; the report is computed once per change of the counters,
    /// the period, the scope or the day. Reading `revision` is what makes the screen follow new listening.
    func report(
        statistics: ListeningStatistics,
        scope: StatisticsScope,
        now: Date,
        calendar: Calendar = .current
    ) -> ListeningStatisticsReport {
        let key = CacheKey(
            revision: statistics.revision,
            period: period,
            offset: offset,
            scope: scope,
            day: ListeningStatistics.dayKey(now, calendar: calendar)
        )
        if let cached, cached.key == key { return cached.report }
        let report = ListeningStatisticsReport(
            counters: statistics.counters, period: period, scope: scope, offset: offset, now: now, calendar: calendar
        )
        cached = (key, report)
        return report
    }

    // MARK: Names and artwork

    /// The report's podcasts that are still followed, largest first.
    func podcastItems(in report: ListeningStatisticsReport, libraryStore: LibraryStore) -> [StatisticsShareItem] {
        let resolved: [(share: StatisticsShare, podcast: StoredPodcast)] = report.podcasts.compactMap { share in
            guard let podcast = libraryStore.podcast(feedID: FeedID(rawValue: share.id)) else { return nil }
            return (share, podcast)
        }
        let largest = resolved.lazy.map { $0.share.fraction }.max() ?? 0
        return resolved.map { share, podcast in
            Self.item(
                id: share.id, scope: .podcast(podcast.feedID), title: podcast.title, seconds: share.seconds,
                fraction: largest > 0 ? share.fraction / largest : 0, artwork: .cover(podcast.artworkURL)
            )
        }
    }

    /// The report's groups that still exist, largest first, with their first three followed podcasts as artwork.
    func groupItems(
        in report: ListeningStatisticsReport,
        libraryStore: LibraryStore,
        groupLibrary: GroupLibrary
    ) -> [StatisticsShareItem] {
        let resolved: [(share: StatisticsShare, group: PodcastGroup)] = report.groups.compactMap { share in
            guard let id = UUID(uuidString: share.id), let group = groupLibrary.group(id: id) else { return nil }
            return (share, group)
        }
        guard !resolved.isEmpty else { return [] }
        let byGUID = Self.podcastsByGUID(libraryStore.podcasts)
        let largest = resolved.lazy.map { $0.share.fraction }.max() ?? 0
        return resolved.map { share, group in
            Self.item(
                id: share.id, scope: .group(group.id), title: group.name, seconds: share.seconds,
                fraction: largest > 0 ? share.fraction / largest : 0,
                artwork: .stack(Self.followedMembers(of: group, byGUID: byGUID).prefix(3).map(\.artworkURL))
            )
        }
    }

    /// The header of a podcast's or group's detail screen; nil when it no longer exists.
    func detailHeader(
        for scope: StatisticsScope,
        report: ListeningStatisticsReport,
        libraryStore: LibraryStore,
        groupLibrary: GroupLibrary
    ) -> StatisticsDetailHeader? {
        switch scope {
        case .all:
            return nil
        case .podcast(let feedID):
            guard let podcast = libraryStore.podcast(feedID: feedID) else { return nil }
            let author = podcast.author?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let parts = [author, Self.episodesPlayed(report.episodesPlayed)].filter { !$0.isEmpty }
            return StatisticsDetailHeader(
                title: podcast.title,
                subtitle: parts.isEmpty ? nil : parts.joined(separator: " · "),
                artwork: .cover(podcast.artworkURL)
            )
        case .group(let id):
            guard let group = groupLibrary.group(id: id) else { return nil }
            let members = Self.followedMembers(of: group, byGUID: Self.podcastsByGUID(libraryStore.podcasts))
            let parts = [GroupSettingsFormat.podcastCount(members.count), Self.episodesPlayed(report.episodesPlayed)]
                .filter { !$0.isEmpty }
            return StatisticsDetailHeader(
                title: group.name,
                subtitle: parts.joined(separator: " · "),
                artwork: .stack(members.prefix(3).map(\.artworkURL))
            )
        }
    }

    // MARK: Helpers

    private static func item(
        id: String, scope: StatisticsScope, title: String, seconds: TimeInterval, fraction: Double,
        artwork: StatisticsArtwork
    ) -> StatisticsShareItem {
        StatisticsShareItem(
            id: id,
            scope: scope,
            title: title,
            subtitle: StatisticsFormat.total(seconds),
            accessibilityLabel: "\(title), \(StatisticsFormat.spokenDuration(seconds))",
            fraction: fraction,
            artwork: artwork
        )
    }

    /// "14 episodes played"; empty before the first completion.
    private static func episodesPlayed(_ count: Int) -> String {
        count > 0 ? "\(count) episode\(count == 1 ? "" : "s") played" : ""
    }

    private static func podcastsByGUID(_ podcasts: [StoredPodcast]) -> [String: StoredPodcast] {
        Dictionary(podcasts.map { ($0.podcastGUID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The group's followed podcasts in the group's order, each once.
    private static func followedMembers(of group: PodcastGroup, byGUID: [String: StoredPodcast]) -> [StoredPodcast] {
        var seen = Set<String>()
        return group.podcastGUIDs.compactMap { guid in
            guard seen.insert(guid).inserted else { return nil }
            return byGUID[guid]
        }
    }
}
