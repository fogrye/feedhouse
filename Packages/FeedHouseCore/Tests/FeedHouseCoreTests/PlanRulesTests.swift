import Foundation
import XCTest
@testable import FeedHouseCore

final class PlanRulesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000_000)

    private func candidate(
        _ item: String,
        podcast: String,
        daysAgo: Double = 1,
        duration: TimeInterval? = nil,
        played: Bool = false
    ) -> GroupCandidate<String> {
        GroupCandidate(
            item: item,
            podcastKey: podcast,
            publicationDate: now.addingTimeInterval(-daysAgo * 86_400),
            duration: duration,
            isPlayed: played,
            episodeType: nil
        )
    }

    private func layout(
        _ upcoming: [GroupCandidate<String>],
        _ plan: [PlanGroup<Int>]
    ) -> PlanLayout<Int, String> {
        PlanRules.layout(upcoming: upcoming, plan: plan, now: now)
    }

    func testEmptyPlanLeavesEverythingInRestInOrder() {
        let upcoming = [
            candidate("b", podcast: "p2", daysAgo: 9),
            candidate("a", podcast: "p1", daysAgo: 1),
            candidate("c", podcast: "p1", daysAgo: 5),
        ]
        let result = layout(upcoming, [])
        XCTAssertEqual(result.sections, [])
        XCTAssertEqual(result.rest, ["b", "a", "c"])
        XCTAssertEqual(result.ordered, ["b", "a", "c"])
        XCTAssertEqual(PlanLayout<Int, String>.empty.ordered, [])
        XCTAssertEqual(PlanLayout<Int, String>.empty, PlanLayout(sections: [], rest: []))
    }

    func testFirstGroupWinsWithOverlappingGroups() {
        let upcoming = [
            candidate("x", podcast: "p1"),
            candidate("y", podcast: "p2"),
            candidate("z", podcast: "p3"),
        ]
        let plan = [
            PlanGroup(id: 1, podcastOrder: ["p1", "p2"], rules: .standard),
            PlanGroup(id: 2, podcastOrder: ["p2", "p3"], rules: .standard),
        ]
        let result = layout(upcoming, plan)
        XCTAssertEqual(result.sections.map(\.groupID), [1, 2])
        XCTAssertEqual(result.sections[0].items, ["x", "y"])
        XCTAssertEqual(result.sections[1].items, ["z"])
        XCTAssertEqual(result.rest, [])
        XCTAssertEqual(result.groupID(for: "y"), 1)
        XCTAssertEqual(result.groupID(for: "z"), 2)
        XCTAssertNil(result.groupID(for: "missing"))
    }

    func testRejectedEpisodeFallsThroughToLaterGroupOrRest() {
        let upcoming = [
            candidate("long", podcast: "p1", duration: 5_000),
            candidate("short", podcast: "p1", duration: 100),
            candidate("played", podcast: "p2", played: true),
        ]
        let strict = GroupPlaybackRules(filters: GroupEpisodeFilters(maximumLength: 1_000))
        let result = layout(upcoming, [
            PlanGroup(id: 1, podcastOrder: ["p1", "p2"], rules: strict),
        ])
        XCTAssertEqual(result.sections[0].items, ["short"])
        XCTAssertEqual(result.rest, ["long", "played"])

        let fallback = layout(upcoming, [
            PlanGroup(id: 1, podcastOrder: ["p1"], rules: strict),
            PlanGroup(id: 2, podcastOrder: ["p1"], rules: .standard),
        ])
        XCTAssertEqual(fallback.sections[0].items, ["short"])
        XCTAssertEqual(fallback.sections[1].items, ["long"])
        XCTAssertEqual(fallback.rest, ["played"])
    }

    func testSectionsAreOrderedByGroupRulesAndRestKeepsUpcomingOrder() {
        let upcoming = [
            candidate("r2", podcast: "other", daysAgo: 8),
            candidate("a-old", podcast: "p1", daysAgo: 8),
            candidate("b-new", podcast: "p2", daysAgo: 1),
            candidate("a-new", podcast: "p1", daysAgo: 2),
            candidate("r1", podcast: "other", daysAgo: 1),
        ]
        let plan = [PlanGroup(id: 7, podcastOrder: ["p1", "p2"], rules: .standard)]
        let result = layout(upcoming, plan)
        XCTAssertEqual(result.sections[0].items, ["a-new", "b-new", "a-old"])
        XCTAssertEqual(result.rest, ["r2", "r1"])
        XCTAssertEqual(result.ordered, ["a-new", "b-new", "a-old", "r2", "r1"])
    }

    func testEveryPlanGroupGetsASectionEvenWhenEmpty() {
        let upcoming = [candidate("x", podcast: "p1")]
        let plan = [
            PlanGroup(id: 1, podcastOrder: ["nobody"], rules: .standard),
            PlanGroup(id: 2, podcastOrder: ["p1"], rules: .standard),
            PlanGroup(id: 3, podcastOrder: [], rules: .standard),
        ]
        let result = layout(upcoming, plan)
        XCTAssertEqual(result.sections.map(\.groupID), [1, 2, 3])
        XCTAssertEqual(result.sections.map(\.items), [[], ["x"], []])
        XCTAssertEqual(result.rest, [])
    }
}
