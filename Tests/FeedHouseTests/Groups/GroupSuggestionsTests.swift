import FeedHouseCore
import Foundation
import XCTest
@testable import FeedHouse

final class GroupSuggestionsTests: XCTestCase {
    func testBucketsUngroupedPodcastsByTopLevelCategory() {
        let podcasts = [
            podcast("a", [PodcastCategory(name: "Tech News", parent: "Technology")]),
            podcast("b", [PodcastCategory(name: "Gadgets", parent: "Technology")]),
            podcast("c", [PodcastCategory(name: "Comedy", parent: nil)]),
            podcast("d", [PodcastCategory(name: "Technology", parent: nil)]),
            podcast("e", [PodcastCategory(name: "Comedy", parent: nil)]),
            podcast("f", [PodcastCategory(name: "History", parent: nil)]),
        ]

        let result = GroupSuggestions.suggestions(podcasts: podcasts, groups: [], dismissedCategories: [])

        XCTAssertEqual(result, [
            GroupSuggestion(category: "Technology", podcastGUIDs: ["a", "b", "d"]),
            GroupSuggestion(category: "Comedy", podcastGUIDs: ["c", "e"]),
        ])
    }

    func testExcludesGroupedPodcastsDismissedCategoriesAndTakenNames() {
        let podcasts = [
            podcast("a", [PodcastCategory(name: "Comedy", parent: nil)]),
            podcast("b", [PodcastCategory(name: "Comedy", parent: nil)]),
            podcast("c", [PodcastCategory(name: "News", parent: nil)]),
            podcast("d", [PodcastCategory(name: "News", parent: nil)]),
            podcast("e", [PodcastCategory(name: "Sports", parent: nil)]),
            podcast("f", [PodcastCategory(name: "Sports", parent: nil)]),
        ]

        // "a" is grouped, leaving one Comedy podcast.
        XCTAssertEqual(
            GroupSuggestions.suggestions(
                podcasts: podcasts, groups: [PodcastGroup(name: "Mine", podcastGUIDs: ["a"])],
                dismissedCategories: ["News", "Sports"]
            ),
            []
        )
        XCTAssertEqual(
            GroupSuggestions.suggestions(
                podcasts: podcasts, groups: [PodcastGroup(name: "news", podcastGUIDs: [])],
                dismissedCategories: ["Sports", "Comedy"]
            ),
            []
        )
    }

    func testBannerMatchesGroupWithMostSharedMembers() {
        let shared = PodcastCategory(name: "Tech News", parent: "Technology")
        let podcasts = [
            podcast("new", [shared]),
            podcast("a", [shared]),
            podcast("b", [shared]),
            podcast("c", [PodcastCategory(name: "Comedy", parent: nil)]),
        ]
        let small = PodcastGroup(name: "Small", podcastGUIDs: ["a"])
        let big = PodcastGroup(name: "Big", podcastGUIDs: ["a", "b", "c"])

        let match = GroupSuggestions.bannerMatch(
            for: podcasts[0], followed: podcasts, groups: [small, big], dismissedPodcasts: []
        )

        XCTAssertEqual(match, GroupBannerMatch(groupID: big.id, groupName: "Big", category: "Tech News"))
    }

    func testBannerFallsBackToTopLevelAndHonoursExclusions() {
        let new = podcast("new", [PodcastCategory(name: "Gadgets", parent: "Technology")])
        let member = podcast("a", [PodcastCategory(name: "Tech News", parent: "Technology")])
        let group = PodcastGroup(name: "Tech", podcastGUIDs: ["a"])
        let podcasts = [new, member]

        XCTAssertEqual(
            GroupSuggestions.bannerMatch(for: new, followed: podcasts, groups: [group], dismissedPodcasts: [])?.category,
            "Technology"
        )
        XCTAssertNil(GroupSuggestions.bannerMatch(for: new, followed: podcasts, groups: [group], dismissedPodcasts: ["new"]))
        var grouped = group
        grouped.podcastGUIDs.append("new")
        XCTAssertNil(GroupSuggestions.bannerMatch(for: new, followed: podcasts, groups: [grouped], dismissedPodcasts: []))
        XCTAssertNil(GroupSuggestions.bannerMatch(for: new, followed: podcasts, groups: [], dismissedPodcasts: []))
    }

    private func podcast(_ guid: String, _ categories: [PodcastCategory]) -> StoredPodcast {
        let url = URL(string: "https://example.com/\(guid).xml")!
        return StoredPodcast(
            feedID: FeedID(rawValue: guid), requestedURL: url, effectiveURL: url, title: guid, author: nil,
            description: nil, artworkURL: nil, websiteURL: nil, categories: categories, copyright: nil,
            podcastGUID: guid
        )
    }
}
