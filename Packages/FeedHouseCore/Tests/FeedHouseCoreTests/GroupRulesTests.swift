import Foundation
import XCTest
@testable import FeedHouseCore

final class GroupRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000_000)

    private func candidate(
        _ item: String,
        podcast: String = "a",
        daysAgo: Double? = nil,
        duration: TimeInterval? = nil,
        played: Bool = false,
        type: EpisodeType? = nil
    ) -> GroupCandidate<String> {
        GroupCandidate(
            item: item,
            podcastKey: podcast,
            publicationDate: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
            duration: duration,
            isPlayed: played,
            episodeType: type
        )
    }

    private func admits(_ candidate: GroupCandidate<String>, _ rules: GroupPlaybackRules) -> Bool {
        GroupRules.admits(candidate, rules: rules, now: now)
    }

    // MARK: Filters

    func testStandardRulesAdmitUnplayedAndRejectPlayed() {
        XCTAssertTrue(admits(candidate("x"), .standard))
        XCTAssertFalse(admits(candidate("x", played: true), .standard))
        XCTAssertFalse(GroupEpisodeFilters.none.isActive)
    }

    func testPlayedIncludeAdmitsPlayedEpisodes() {
        let rules = GroupPlaybackRules(playedEpisodes: .include)
        XCTAssertTrue(admits(candidate("x", played: true), rules))
    }

    func testMaximumLengthRejectsLongerAndPassesUnknownDuration() {
        let rules = GroupPlaybackRules(filters: GroupEpisodeFilters(maximumLength: 1_800))
        XCTAssertTrue(rules.filters.isActive)
        XCTAssertTrue(admits(candidate("short", duration: 1_800), rules))
        XCTAssertFalse(admits(candidate("long", duration: 1_801), rules))
        XCTAssertTrue(admits(candidate("unknown", duration: nil), rules))
    }

    func testPerPodcastLimitMakesFiltersActiveButIsNotJudgedPerEpisode() {
        let rules = GroupPlaybackRules(filters: GroupEpisodeFilters(perPodcastLimit: 3))
        XCTAssertTrue(rules.filters.isActive)
        // A rank among a podcast's episodes: whoever lists them applies it, so `admits` passes any episode.
        XCTAssertTrue(admits(candidate("any"), rules))
    }

    func testPublishedWithinIntervals() {
        XCTAssertNil(GroupPublishedWithin.anyTime.interval)
        XCTAssertEqual(GroupPublishedWithin.pastDay.interval, 86_400)
        XCTAssertEqual(GroupPublishedWithin.pastWeek.interval, 7 * 86_400)
        XCTAssertEqual(GroupPublishedWithin.pastMonth.interval, 30 * 86_400)
        XCTAssertEqual(GroupPublishedWithin.pastThreeMonths.interval, 90 * 86_400)
    }

    func testPublishedWithinRejectsOlderAndPassesBoundaryAndNilDate() {
        let rules = GroupPlaybackRules(filters: GroupEpisodeFilters(publishedWithin: .pastWeek))
        XCTAssertTrue(admits(candidate("fresh", daysAgo: 6.9), rules))
        XCTAssertTrue(admits(candidate("edge", daysAgo: 7), rules))
        XCTAssertFalse(admits(candidate("old", daysAgo: 7.1), rules))
        XCTAssertTrue(admits(candidate("undated", daysAgo: nil), rules))
        let anyTime = GroupPlaybackRules()
        XCTAssertTrue(admits(candidate("ancient", daysAgo: 4_000), anyTime))
    }

    func testTrailerAndBonusRejectedOnlyWhenFilterIsOn() {
        let on = GroupPlaybackRules(filters: GroupEpisodeFilters(skipsTrailersAndBonus: true))
        XCTAssertFalse(admits(candidate("t", type: .trailer), on))
        XCTAssertFalse(admits(candidate("b", type: .bonus), on))
        XCTAssertTrue(admits(candidate("f", type: .full), on))
        XCTAssertTrue(admits(candidate("n", type: nil), on))
        XCTAssertTrue(admits(candidate("t", type: .trailer), .standard))
        XCTAssertTrue(admits(candidate("b", type: .bonus), .standard))
    }

    func testFiltersCombine() {
        let rules = GroupPlaybackRules(filters: GroupEpisodeFilters(
            maximumLength: 600, publishedWithin: .pastDay, skipsTrailersAndBonus: true
        ))
        XCTAssertTrue(admits(candidate("ok", daysAgo: 0.5, duration: 300, type: .full), rules))
        XCTAssertFalse(admits(candidate("long", daysAgo: 0.5, duration: 700, type: .full), rules))
        XCTAssertFalse(admits(candidate("old", daysAgo: 2, duration: 300, type: .full), rules))
        XCTAssertFalse(admits(candidate("bonus", daysAgo: 0.5, duration: 300, type: .bonus), rules))
    }

    func testRulesCodableRoundTrip() throws {
        let rules = GroupPlaybackRules(
            episodeOrder: .oldestFirst,
            rotation: .podcastByPodcast,
            playedEpisodes: .include,
            filters: GroupEpisodeFilters(maximumLength: 900, publishedWithin: .pastMonth, skipsTrailersAndBonus: true)
        )
        let decoded = try JSONDecoder().decode(GroupPlaybackRules.self, from: JSONEncoder().encode(rules))
        XCTAssertEqual(decoded, rules)
    }

    // MARK: Ordering

    private func order(
        _ candidates: [GroupCandidate<String>],
        podcasts: [String] = ["a", "b", "c"],
        rotation: GroupRotation,
        episodes: GroupEpisodeOrder = .newestFirst
    ) -> [String] {
        GroupRules.ordered(
            candidates,
            podcastOrder: podcasts,
            rules: GroupPlaybackRules(episodeOrder: episodes, rotation: rotation)
        )
    }

    private var sample: [GroupCandidate<String>] {
        [
            candidate("a1", podcast: "a", daysAgo: 1),
            candidate("b1", podcast: "b", daysAgo: 2),
            candidate("a2", podcast: "a", daysAgo: 5),
            candidate("c1", podcast: "c", daysAgo: 3),
            candidate("b2", podcast: "b", daysAgo: 4),
            candidate("a3", podcast: "a", daysAgo: 9),
        ]
    }

    func testOnePerPodcastNewestFirstRoundRobin() {
        XCTAssertEqual(order(sample, rotation: .onePerPodcast), ["a1", "b1", "c1", "a2", "b2", "a3"])
    }

    func testOnePerPodcastOldestFirstRoundRobin() {
        XCTAssertEqual(
            order(sample, rotation: .onePerPodcast, episodes: .oldestFirst),
            ["a3", "b2", "c1", "a2", "b1", "a1"]
        )
    }

    func testOnePerPodcastFollowsPodcastOrder() {
        XCTAssertEqual(
            order(sample, podcasts: ["c", "b", "a"], rotation: .onePerPodcast),
            ["c1", "b1", "a1", "b2", "a2", "a3"]
        )
    }

    func testByReleaseDateIgnoresPodcastOrder() {
        XCTAssertEqual(order(sample, rotation: .byReleaseDate), ["a1", "b1", "c1", "b2", "a2", "a3"])
        XCTAssertEqual(
            order(sample, podcasts: ["c", "b", "a"], rotation: .byReleaseDate, episodes: .oldestFirst),
            ["a3", "a2", "b2", "c1", "b1", "a1"]
        )
    }

    func testPodcastByPodcastBothOrders() {
        XCTAssertEqual(order(sample, rotation: .podcastByPodcast), ["a1", "a2", "a3", "b1", "b2", "c1"])
        XCTAssertEqual(
            order(sample, podcasts: ["b", "c", "a"], rotation: .podcastByPodcast, episodes: .oldestFirst),
            ["b2", "b1", "c1", "a3", "a2", "a1"]
        )
    }

    func testUnlistedPodcastsFollowInFirstSeenOrder() {
        let candidates = [
            candidate("z1", podcast: "z", daysAgo: 1),
            candidate("a1", podcast: "a", daysAgo: 1),
            candidate("y1", podcast: "y", daysAgo: 1),
            candidate("z2", podcast: "z", daysAgo: 2),
            candidate("a2", podcast: "a", daysAgo: 2),
        ]
        XCTAssertEqual(
            order(candidates, podcasts: ["a"], rotation: .onePerPodcast),
            ["a1", "z1", "y1", "a2", "z2"]
        )
        XCTAssertEqual(
            order(candidates, podcasts: ["a"], rotation: .podcastByPodcast),
            ["a1", "a2", "z1", "z2", "y1"]
        )
    }

    func testPodcastOrderKeysWithoutCandidatesAndDuplicatesAreIgnored() {
        let result = order(sample, podcasts: ["missing", "b", "b", "a"], rotation: .podcastByPodcast)
        XCTAssertEqual(result, ["b1", "b2", "a1", "a2", "a3", "c1"])
    }

    func testNilDatesSortLastInBothOrdersAndTiesKeepInputOrder() {
        let candidates = [
            candidate("n1", daysAgo: nil),
            candidate("d1", daysAgo: 3),
            candidate("n2", daysAgo: nil),
            candidate("d2", daysAgo: 3),
            candidate("d3", daysAgo: 1),
        ]
        XCTAssertEqual(
            order(candidates, rotation: .podcastByPodcast),
            ["d3", "d1", "d2", "n1", "n2"]
        )
        XCTAssertEqual(
            order(candidates, rotation: .podcastByPodcast, episodes: .oldestFirst),
            ["d1", "d2", "d3", "n1", "n2"]
        )
        XCTAssertEqual(
            order(candidates, rotation: .byReleaseDate, episodes: .oldestFirst),
            ["d1", "d2", "d3", "n1", "n2"]
        )
    }

    func testOrderedKeepsEveryCandidateAndHandlesEmptyInput() {
        XCTAssertEqual(order([], rotation: .onePerPodcast), [])
        for rotation in GroupRotation.allCases {
            XCTAssertEqual(Set(order(sample, rotation: rotation)), Set(sample.map(\.item)))
        }
    }

    func testLeadingItemTakesItsPodcastsFirstTurnEvenWhenANewerEpisodeOfItIsQueued() {
        // b1 is playing; a newer b2 arrived. Without `leading`, b2 would take b's turn and b1 a second one.
        let candidates = [
            candidate("b1", podcast: "b", daysAgo: 2),
            candidate("b2", podcast: "b", daysAgo: 1),
            candidate("c1", podcast: "c", daysAgo: 1),
            candidate("a2", podcast: "a", daysAgo: 3)
        ]
        let rules = GroupPlaybackRules(rotation: .onePerPodcast)
        let podcasts = ["b", "c", "a"]

        XCTAssertEqual(
            GroupRules.ordered(candidates, podcastOrder: podcasts, rules: rules), ["b2", "c1", "a2", "b1"]
        )
        XCTAssertEqual(
            GroupRules.ordered(candidates, podcastOrder: podcasts, rules: rules, leading: "b1"),
            ["b1", "c1", "a2", "b2"]
        )
        // A leading item that isn't a candidate changes nothing.
        XCTAssertEqual(
            GroupRules.ordered(candidates, podcastOrder: podcasts, rules: rules, leading: "zz"),
            ["b2", "c1", "a2", "b1"]
        )
        let plan = [PlanGroup(id: 1, podcastOrder: podcasts, rules: rules)]
        XCTAssertEqual(
            PlanRules.layout(upcoming: candidates, plan: plan, now: now, leading: ["b1"]).ordered,
            ["b1", "c1", "a2", "b2"]
        )
    }

    func testLeadingItemGoesFirstByReleaseDateAndEachGroupTakesOnlyItsOwnLeader() {
        let candidates = [
            candidate("b1", podcast: "b", daysAgo: 2),
            candidate("b2", podcast: "b", daysAgo: 1),
            candidate("c1", podcast: "c", daysAgo: 3)
        ]
        let byDate = GroupPlaybackRules(rotation: .byReleaseDate)
        XCTAssertEqual(GroupRules.ordered(candidates, podcastOrder: ["b", "c"], rules: byDate), ["b2", "b1", "c1"])
        XCTAssertEqual(
            GroupRules.ordered(candidates, podcastOrder: ["b", "c"], rules: byDate, leading: "c1"), ["c1", "b2", "b1"]
        )
        // Two groups, a leader for each: neither reorders the other.
        let plan = [
            PlanGroup(id: 1, podcastOrder: ["b"], rules: byDate),
            PlanGroup(id: 2, podcastOrder: ["c"], rules: byDate)
        ]
        let layout = PlanRules.layout(upcoming: candidates, plan: plan, now: now, leading: ["c1", "b1"])
        XCTAssertEqual(layout.sections.map(\.items), [["b1", "b2"], ["c1"]])
    }
}
