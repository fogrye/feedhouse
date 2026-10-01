import Foundation
import XCTest
@testable import PodKnot
import PodKnotCore

@MainActor
final class HistoryViewModelTests: XCTestCase {
    private let feed = FeedID(rawValue: "https://example.com/feed.xml")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    func testDayTitlesNameRecentDaysThenDates() {
        XCTAssertEqual(title(daysAgo: 0), "Today")
        XCTAssertEqual(title(daysAgo: 1), "Yesterday")
        XCTAssertEqual(title(daysAgo: 3), "Tuesday")
        XCTAssertEqual(title(daysAgo: 6), "Saturday")
        XCTAssertEqual(title(daysAgo: 7), "January 8")
        XCTAssertEqual(title(daysAgo: 26), "December 20, 2026")
    }

    func testOnlyListenedEpisodesAppearNewestFirstGroupedByDay() {
        let episodes = [
            episode("older", listenedAt: now.addingTimeInterval(-3 * day)),
            episode("today", listenedAt: now.addingTimeInterval(-3600)),
            episode("finished", listenedAt: now.addingTimeInterval(-7200), played: true),
            episode("markedPlayed", played: true, completedAt: now),
            episode("neverPlayed"),
            episode("otherFeed", feed: FeedID(rawValue: "https://example.com/other.xml"), listenedAt: now),
        ]

        let sections = sections(episodes)

        XCTAssertEqual(sections.map(\.title), ["Today", "Tuesday"])
        XCTAssertEqual(sections.map { $0.entries.map(\.id.guid) }, [["today", "finished"], ["older"]])
        XCTAssertEqual(sections.first?.entries.first?.podcastTitle, "The Vergecast")
    }

    func testRemoteListeningIsDatedByItsLastUpdate() {
        let episodes = [
            episode("remote", furthest: 120, updatedAt: now.addingTimeInterval(-day)),
            episode("local", listenedAt: now.addingTimeInterval(-60)),
        ]

        let sections = sections(episodes)

        XCTAssertEqual(sections.map(\.title), ["Today", "Yesterday"])
        XCTAssertEqual(sections.last?.entries.map(\.id.guid), ["remote"])
    }

    func testCurrentEpisodeLeadsTodayBeforeItsFirstCheckpoint() {
        let episodes = [
            episode("earlier", listenedAt: now.addingTimeInterval(-60)),
            episode("justStarted"),
        ]

        let sections = sections(episodes, current: id("justStarted"))

        XCTAssertEqual(sections.first?.entries.map(\.id.guid), ["justStarted", "earlier"])
    }

    func testFiltersSplitInProgressFromFinished() {
        let episodes = [
            episode("started", listenedAt: now.addingTimeInterval(-60)),
            episode("finished", listenedAt: now.addingTimeInterval(-120), played: true),
        ]

        XCTAssertEqual(guids(sections(episodes, filter: .inProgress)), ["started"])
        XCTAssertEqual(guids(sections(episodes, filter: .finished)), ["finished"])
        XCTAssertEqual(guids(sections(episodes, filter: .all)), ["started", "finished"])
    }

    func testSearchMatchesEpisodeAndPodcastTitlesWithinTheFilter() {
        let episodes = [
            episode("The AI browser wars", listenedAt: now.addingTimeInterval(-60)),
            episode("Who owns AI training data", listenedAt: now.addingTimeInterval(-120), played: true),
            episode("Brutalism", listenedAt: now.addingTimeInterval(-180)),
        ]

        XCTAssertEqual(guids(sections(episodes, query: " ai ")), ["The AI browser wars", "Who owns AI training data"])
        XCTAssertEqual(guids(sections(episodes, filter: .inProgress, query: "ai")), ["The AI browser wars"])
        XCTAssertEqual(guids(sections(episodes, query: "vergecast")).count, 3)
        XCTAssertTrue(sections(episodes, query: "nothing like this").isEmpty)
    }

    func testDetailShowsTimeLeftOrFinished() {
        XCTAssertEqual(
            HistoryViewModel.detail(podcastTitle: "Hard Fork", state: .inProgress(progress: 0.3), remaining: 700),
            "Hard Fork · 12 min left"
        )
        XCTAssertEqual(
            HistoryViewModel.detail(podcastTitle: "Decoder", state: .played, remaining: 0),
            "Decoder · Finished"
        )
        XCTAssertEqual(
            HistoryViewModel.detail(podcastTitle: "Decoder", state: .inProgress(progress: 0), remaining: nil),
            "Decoder"
        )
    }

    /// A gPodder sync can date thousands of finished episodes to one day; grouping them must stay linear.
    /// No wall-clock bound: linear grouping of this many takes well under a second, while quadratic grouping
    /// (10^10 steps) runs far past the per-test time allowance.
    func testHundredThousandSyncedEpisodesOnOneDayGroupIntoOneSection() {
        let count = 100_000
        let episodes = (0 ..< count).map {
            episode("synced-\($0)", furthest: 3600, updatedAt: now, played: true, completedAt: now)
        }

        let sections = sections(episodes)

        XCTAssertEqual(sections.map(\.entries.count), [count])
    }

    // MARK: Helpers

    private func title(daysAgo: Double) -> String {
        HistoryViewModel.dayTitle(now.addingTimeInterval(-daysAgo * day), now: now, calendar: calendar)
    }

    private func sections(
        _ episodes: [StoredEpisode],
        current: EpisodeID? = nil,
        filter: HistoryViewModel.Filter = .all,
        query: String = ""
    ) -> [HistoryViewModel.DaySection] {
        HistoryViewModel.sections(
            episodes: episodes,
            podcasts: [podcast()],
            current: current,
            filter: filter,
            query: query,
            now: now,
            calendar: calendar
        )
    }

    private func guids(_ sections: [HistoryViewModel.DaySection]) -> [String] {
        sections.flatMap { $0.entries.map(\.id.guid) }
    }

    private func id(_ guid: String, feed: FeedID? = nil) -> EpisodeID {
        EpisodeID(feedID: feed ?? self.feed, guid: guid)
    }

    private func podcast() -> StoredPodcast {
        let url = URL(string: feed.rawValue)!
        return StoredPodcast(
            feedID: feed, requestedURL: url, effectiveURL: url, title: "The Vergecast",
            author: nil, description: nil, artworkURL: nil, websiteURL: nil,
            categories: [], copyright: nil
        )
    }

    private func episode(
        _ guid: String,
        feed: FeedID? = nil,
        listenedAt: Date? = nil,
        furthest: TimeInterval? = nil,
        updatedAt: Date? = nil,
        played: Bool = false,
        completedAt: Date? = nil
    ) -> StoredEpisode {
        StoredEpisode(
            id: id(guid, feed: feed),
            title: guid,
            author: nil,
            description: nil,
            enclosureURL: URL(string: "https://example.com/\(guid.hashValue).mp3")!,
            publicationDate: nil,
            duration: 3600,
            artworkURL: nil,
            progress: listenedAt == nil ? 0 : 600,
            listening: ListeningState(
                passID: UUID(),
                position: listenedAt == nil ? 0 : 600,
                furthestPosition: furthest ?? (listenedAt == nil ? 0 : 600),
                isPlayed: played,
                completedAt: completedAt ?? (played ? listenedAt : nil),
                updatedAt: updatedAt ?? listenedAt ?? completedAt
            ),
            controlRevision: 0,
            lastListenedAt: listenedAt,
            download: nil,
            chaptersData: nil
        )
    }
}
