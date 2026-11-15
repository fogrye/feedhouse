import Foundation
import FeedHouseCore
import XCTest
@testable import FeedHouse

@MainActor
final class GroupLibraryTests: XCTestCase {
    func testCreateGroupPinsAndPersists() throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        let group = library.createGroup(name: "  Tech  ", podcastGUIDs: ["a", "b", "a"])!

        XCTAssertEqual(group.name, "Tech")
        XCTAssertEqual(group.podcastGUIDs, ["a", "b"])
        XCTAssertTrue(group.isPinned)
        XCTAssertEqual(library.group(id: group.id), group)

        let reopened = GroupLibrary(defaults: defaults)
        XCTAssertEqual(reopened.groups, [group])
    }

    func testUpdateWritesOnlyWhenChanged() throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        let group = library.createGroup(name: "A", podcastGUIDs: [])!
        var calls = 0
        library.onPlanOrGroupsChanged = { calls += 1 }

        library.update(group.id) { $0.name = "A" }
        XCTAssertEqual(calls, 0)
        library.update(group.id) { $0.keepsOnWatch = true }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(library.group(id: group.id)?.keepsOnWatch == true)
    }

    func testMoveGroupsReorders() throws {
        let library = GroupLibrary(defaults: try makeIsolatedDefaults())
        let a = library.createGroup(name: "A", podcastGUIDs: [])!
        let b = library.createGroup(name: "B", podcastGUIDs: [])!
        let c = library.createGroup(name: "C", podcastGUIDs: [])!

        library.moveGroups(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(library.groups.map(\.id), [c.id, a.id, b.id])
        library.moveGroups(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        XCTAssertEqual(library.groups.map(\.id), [a.id, b.id, c.id])
    }

    func testPinning() throws {
        let library = GroupLibrary(defaults: try makeIsolatedDefaults())
        let group = library.createGroup(name: "A", podcastGUIDs: [])!
        library.setPinned(false, for: group.id)
        XCTAssertEqual(library.group(id: group.id)?.isPinned, false)
        library.setPinned(true, for: group.id)
        XCTAssertEqual(library.group(id: group.id)?.isPinned, true)
    }

    func testMembership() throws {
        let library = GroupLibrary(defaults: try makeIsolatedDefaults())
        let a = library.createGroup(name: "A", podcastGUIDs: ["x"])!
        let b = library.createGroup(name: "B", podcastGUIDs: [])!

        library.setGroups([a.id, b.id], forPodcast: "y")
        XCTAssertEqual(library.groups(containing: "y").map(\.id), [a.id, b.id])
        XCTAssertEqual(library.group(id: a.id)?.podcastGUIDs, ["x", "y"])

        library.setGroups([b.id], forPodcast: "y")
        XCTAssertEqual(library.groups(containing: "y").map(\.id), [b.id])

        library.addPodcast("z", to: b.id)
        library.addPodcast("z", to: b.id)
        XCTAssertEqual(library.group(id: b.id)?.podcastGUIDs, ["y", "z"])
    }

    func testPlanDropsUnknownAndDuplicateGroups() throws {
        let library = GroupLibrary(defaults: try makeIsolatedDefaults())
        let a = library.createGroup(name: "A", podcastGUIDs: [])!
        let b = library.createGroup(name: "B", podcastGUIDs: [])!

        library.setPlan(UpNextPlan(groupIDs: [b.id, UUID(), a.id, b.id], afterPlan: .stop))
        XCTAssertEqual(library.plan, UpNextPlan(groupIDs: [b.id, a.id], afterPlan: .stop))
    }

    func testDeleteGroupDropsItFromPlan() throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        let a = library.createGroup(name: "A", podcastGUIDs: [])!
        let b = library.createGroup(name: "B", podcastGUIDs: [])!
        library.setPlan(UpNextPlan(groupIDs: [a.id, b.id]))

        library.deleteGroup(a.id)

        XCTAssertEqual(library.groups.map(\.id), [b.id])
        XCTAssertEqual(library.plan.groupIDs, [b.id])
        XCTAssertEqual(GroupLibrary(defaults: defaults).plan.groupIDs, [b.id])
    }

    func testPlanAndGroupChangesNotifyPlanner() throws {
        let library = GroupLibrary(defaults: try makeIsolatedDefaults())
        var calls = 0
        library.onPlanOrGroupsChanged = { calls += 1 }
        let group = library.createGroup(name: "A", podcastGUIDs: [])!
        library.setPlan(UpNextPlan(groupIDs: [group.id]))
        library.setPlan(UpNextPlan(groupIDs: [group.id]))
        library.deleteGroup(group.id)
        XCTAssertEqual(calls, 3)
    }

    func testDecodesPayloadMissingNewerFields() throws {
        let id = UUID()
        let json = #"[{"id":"\#(id.uuidString)","name":"Old","podcastGUIDs":["a"]}]"#
        let defaults = try makeIsolatedDefaults()
        defaults.set(Data(json.utf8), forKey: GroupPreferences.groupsKey)

        let group = try XCTUnwrap(GroupLibrary(defaults: defaults).group(id: id))

        XCTAssertEqual(group.name, "Old")
        XCTAssertEqual(group.podcastGUIDs, ["a"])
        XCTAssertTrue(group.isPinned)
        XCTAssertFalse(group.hasCustomPodcastOrder)
        XCTAssertFalse(group.keepsOnWatch)
        XCTAssertNil(group.downloads)
        XCTAssertEqual(group.rules, .standard)
    }

    func testOneUndecodableGroupDoesNotTakeTheOthersWithIt() throws {
        let good = UUID()
        let alsoGood = UUID()
        let json = """
        [{"id":"\(good.uuidString)","name":"Good","podcastGUIDs":["a"]},
         {"id":"not-a-uuid","name":"Broken","podcastGUIDs":["b"]},
         {"id":"\(alsoGood.uuidString)","name":"Also good","podcastGUIDs":["c"]}]
        """
        let defaults = try makeIsolatedDefaults()
        defaults.set(Data(json.utf8), forKey: GroupPreferences.groupsKey)

        let library = GroupLibrary(defaults: defaults)

        XCTAssertEqual(library.groups.map(\.id), [good, alsoGood])
        XCTAssertFalse(library.groupsAreReadOnly)
        library.createGroup(name: "New", podcastGUIDs: [])
        XCTAssertEqual(GroupLibrary(defaults: defaults).groups.map(\.name), ["Good", "Also good", "New"])
    }

    func testValuesFromANewerBuildFallBackToDefaultsInsteadOfFailing() throws {
        let id = UUID()
        let json = """
        [{"id":"\(id.uuidString)","name":"Newer","podcastGUIDs":["a"],
          "rules":{"episodeOrder":"shuffled","rotation":"byReleaseDate","playedEpisodes":"someday",
                   "filters":{"maximumLength":600,"publishedWithin":"pastDecade","skipsTrailersAndBonus":true}}}]
        """
        let defaults = try makeIsolatedDefaults()
        defaults.set(Data(json.utf8), forKey: GroupPreferences.groupsKey)
        let planID = UUID()
        defaults.set(
            Data(#"{"groupIDs":["\#(id.uuidString)","\#(planID.uuidString)"],"afterPlan":"loop"}"#.utf8),
            forKey: GroupPreferences.planKey
        )

        let library = GroupLibrary(defaults: defaults)

        let rules = try XCTUnwrap(library.group(id: id)).rules
        XCTAssertEqual(rules.episodeOrder, .newestFirst)
        XCTAssertEqual(rules.rotation, .byReleaseDate)
        XCTAssertEqual(rules.playedEpisodes, .skip)
        XCTAssertEqual(rules.filters.maximumLength, 600)
        XCTAssertEqual(rules.filters.publishedWithin, .anyTime)
        XCTAssertTrue(rules.filters.skipsTrailersAndBonus)
        XCTAssertEqual(library.plan, UpNextPlan(groupIDs: [id], afterPlan: .stop))
    }

    func testAPerPodcastLimitThisBuildDoesNotOfferReadsAsNoLimit() throws {
        let kept = UUID()
        let unknown = UUID()
        let json = """
        [{"id":"\(kept.uuidString)","name":"Kept","podcastGUIDs":["a"],"rules":{"filters":{"perPodcastLimit":3}}},
         {"id":"\(unknown.uuidString)","name":"Unknown","podcastGUIDs":["b"],"rules":{"filters":{"perPodcastLimit":4}}}]
        """
        let defaults = try makeIsolatedDefaults()
        defaults.set(Data(json.utf8), forKey: GroupPreferences.groupsKey)

        let library = GroupLibrary(defaults: defaults)

        XCTAssertEqual(library.group(id: kept)?.rules.filters.perPodcastLimit, 3)
        XCTAssertNil(library.group(id: unknown)?.rules.filters.perPodcastLimit)
    }

    func testAPlanFromAnEarlierBuildStopsAfterThePlanAndKeepsItsGroups() throws {
        let id = UUID()
        let group = PodcastGroup(id: id, name: "Tech", podcastGUIDs: ["a"])
        let defaults = try makeIsolatedDefaults()
        defaults.set(GroupPreferences.encode([group]), forKey: GroupPreferences.groupsKey)
        defaults.set(
            Data(#"{"groupIDs":["\#(id.uuidString)"],"afterPlan":"playEverythingElse"}"#.utf8),
            forKey: GroupPreferences.planKey
        )

        let library = GroupLibrary(defaults: defaults)

        XCTAssertEqual(library.plan.afterPlan, .stop)
        XCTAssertEqual(library.plan.revision, UpNextPlan.currentRevision)
        XCTAssertEqual(library.plan.groupIDs, [id])

        // A plan this build wrote keeps the choice the listener made.
        library.setPlan(UpNextPlan(groupIDs: [id], afterPlan: .playEverythingElse))
        XCTAssertEqual(GroupLibrary(defaults: defaults).plan.afterPlan, .playEverythingElse)
    }

    func testGroupsAreNeverWrittenWhileTheStoredValueCannotBeRead() async throws {
        let defaults = try makeIsolatedDefaults()
        let unreadable = Data(#"{"groups":"from a newer build"}"#.utf8)
        defaults.set(unreadable, forKey: GroupPreferences.groupsKey)
        let library = GroupLibrary(defaults: defaults)
        XCTAssertTrue(library.groupsAreReadOnly)

        XCTAssertNil(library.createGroup(name: "New", podcastGUIDs: []))
        library.setPlan(UpNextPlan(groupIDs: [UUID()]))

        XCTAssertTrue(library.groups.isEmpty)
        XCTAssertEqual(defaults.data(forKey: GroupPreferences.groupsKey), unreadable)

        // A later value that reads fine lifts the restriction.
        let external = PodcastGroup(name: "From iCloud", podcastGUIDs: ["a"])
        defaults.set(GroupPreferences.encode([external]), forKey: GroupPreferences.groupsKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        for _ in 0 ..< 100 where library.groups.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(library.groups, [external])
        XCTAssertFalse(library.groupsAreReadOnly)
        library.createGroup(name: "New", podcastGUIDs: [])
        XCTAssertEqual(library.groups.map(\.name), ["From iCloud", "New"])
    }

    func testNewGroupStaysOnScreenWithAnAlertWhileGroupsCannotBeChanged() async throws {
        let defaults = try makeIsolatedDefaults()
        defaults.set(Data(#"{"groups":"from a newer build"}"#.utf8), forKey: GroupPreferences.groupsKey)
        let library = GroupLibrary(defaults: defaults)
        let store = try await LibraryStore.open(inMemory: true)
        let viewModel = NewGroupViewModel(route: NewGroupRoute(name: "Mine"))

        XCTAssertNil(viewModel.create(in: library, libraryStore: store))
        XCTAssertTrue(viewModel.creationFailed)
        // The screen stays usable: nothing was created, so Create Group can be tried again.
        XCTAssertTrue(viewModel.canCreate)
        XCTAssertTrue(library.groups.isEmpty)

        let writable = GroupLibrary(defaults: try makeIsolatedDefaults())
        viewModel.creationFailed = false
        let group = try XCTUnwrap(viewModel.create(in: writable, libraryStore: store))
        XCTAssertEqual(group.name, "Mine")
        XCTAssertFalse(viewModel.creationFailed)
        XCTAssertFalse(viewModel.canCreate)
    }

    func testThePlanKeepsItsGroupsWhileTheStoredGroupsCannotBeRead() throws {
        let defaults = try makeIsolatedDefaults()
        let id = UUID()
        defaults.set(Data("garbage".utf8), forKey: GroupPreferences.groupsKey)
        defaults.set(GroupPreferences.encode(UpNextPlan(groupIDs: [id], afterPlan: .stop)), forKey: GroupPreferences.planKey)

        let library = GroupLibrary(defaults: defaults)

        XCTAssertEqual(library.plan, UpNextPlan(groupIDs: [id], afterPlan: .stop))
    }

    func testThePlanKeepsItsHeadAndDropsItWithTheLastGroup() throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        let group = library.createGroup(name: "A", podcastGUIDs: [])!
        let feed = FeedID(rawValue: "feed")
        let head = [EpisodeID(feedID: feed, guid: "b"), EpisodeID(feedID: feed, guid: "a")]

        library.setPlan(UpNextPlan(groupIDs: [group.id], headEpisodeIDs: head + [head[0]]))

        XCTAssertEqual(library.plan.headEpisodeIDs, head)
        XCTAssertEqual(GroupLibrary(defaults: defaults).plan.headEpisodeIDs, head)

        library.deleteGroup(group.id)

        XCTAssertTrue(library.plan.headEpisodeIDs.isEmpty)
    }

    func testReloadsWhenDefaultsChangeExternally() async throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        var calls = 0
        library.onPlanOrGroupsChanged = { calls += 1 }
        let external = PodcastGroup(name: "From iCloud", podcastGUIDs: ["a"])
        defaults.set(GroupPreferences.encode([external]), forKey: GroupPreferences.groupsKey)
        defaults.set(GroupPreferences.encode(["Tech"]), forKey: GroupPreferences.dismissedSuggestionsKey)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)

        for _ in 0 ..< 100 where library.groups.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(library.groups, [external])
        XCTAssertEqual(library.dismissedSuggestionCategories, ["Tech"])
        // Our own persistence echoing back must not announce again.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(calls, 1)
    }

    func testDismissals() throws {
        let defaults = try makeIsolatedDefaults()
        let library = GroupLibrary(defaults: defaults)
        library.dismissSuggestion(category: "News")
        library.dismissBanner(podcastGUID: "p")
        let reopened = GroupLibrary(defaults: defaults)
        XCTAssertEqual(reopened.dismissedSuggestionCategories, ["News"])
        XCTAssertEqual(reopened.dismissedBannerPodcasts, ["p"])
    }
}
