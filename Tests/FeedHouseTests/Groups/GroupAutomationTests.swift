import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// Live updates through the real refresh path: a refresh commits new episodes and the groups that want them put them
/// in Up Next. Also the pure pieces: what a live-updates group admits, and which feeds stay on the Watch.
final class GroupAutomationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3_600

    private var old: Date { now.addingTimeInterval(-240 * hour) }

    // MARK: Live updates

    @MainActor
    func testRefreshQueuesOnlyAdmittedNewEpisodesOfPodcastsInLiveUpdateGroups() async throws {
        let app = try await Harness.make(self, now: now)
        let filtered = try await app.follow("filtered", episodes: [("old", old, 600)])
        let quiet = try await app.follow("quiet", episodes: [("old", old, 600)])
        _ = try await app.follow("ungrouped", episodes: [("old", old, 600)])
        let live = app.groups.createGroup(name: "Live", podcastGUIDs: [filtered.guid])!
        app.groups.update(live.id) {
            $0.liveUpdates = true
            $0.rules.filters = GroupEpisodeFilters(maximumLength: 600, skipsTrailersAndBonus: true)
        }
        app.groups.createGroup(name: "Quiet", podcastGUIDs: [quiet.guid])

        let service = app.refreshService(updated: [
            "filtered": [
                ("old", old, 600, nil),
                ("short", now.addingTimeInterval(-2 * hour), 300, nil),
                ("long", now.addingTimeInterval(-hour), 1_200, nil),
                ("trailer", now.addingTimeInterval(-hour), 120, .trailer),
            ],
            "quiet": [("old", old, 600, nil), ("fresh", now.addingTimeInterval(-hour), 300, nil)],
            "ungrouped": [("old", old, 600, nil), ("fresh", now.addingTimeInterval(-hour), 300, nil)],
        ])
        let summary = await service.refreshDueFeeds(reason: .manual)

        XCTAssertEqual(summary.succeeded, 3)
        XCTAssertEqual(summary.newEpisodes, 5)
        XCTAssertEqual(app.queue, [filtered["short"]])
    }

    @MainActor
    func testEpisodesQueueOldestFirstOnceEvenWhenSeveralGroupsWantThem() async throws {
        let app = try await Harness.make(self, now: now)
        let show = try await app.follow("show", episodes: [("old", old, 600)])
        for name in ["Morning", "Commute"] {
            let group = app.groups.createGroup(name: name, podcastGUIDs: [show.guid])!
            app.groups.update(group.id) { $0.liveUpdates = true }
        }

        let service = app.refreshService(updated: [
            "show": [
                ("old", old, 600, nil),
                ("newer", now.addingTimeInterval(-hour), 600, nil),
                ("newest", now.addingTimeInterval(-hour / 2), 600, nil),
                ("middle", now.addingTimeInterval(-2 * hour), 600, nil),
            ],
        ])
        _ = await service.refreshDueFeeds(reason: .manual)

        XCTAssertEqual(app.queue, [show["middle"], show["newer"], show["newest"]])
    }

    @MainActor
    func testScheduledRefreshQueuesLikeAManualOne() async throws {
        let app = try await Harness.make(self, now: now)
        let show = try await app.follow("show", episodes: [("old", old, 600)])
        let group = app.groups.createGroup(name: "Live", podcastGUIDs: [show.guid])!
        app.groups.update(group.id) { $0.liveUpdates = true }

        let service = app.refreshService(updated: [
            "show": [("old", old, 600, nil), ("fresh", now.addingTimeInterval(-hour), 600, nil)],
        ])
        _ = await service.refreshDueFeeds(reason: .scheduled)

        XCTAssertEqual(app.queue, [show["fresh"]])
    }

    @MainActor
    func testEpisodesAlreadyInUpNextAreNotQueuedAgain() async throws {
        let app = try await Harness.make(self, now: now)
        let show = try await app.follow("show", episodes: [("old", old, 600)])
        let group = app.groups.createGroup(name: "Live", podcastGUIDs: [show.guid])!
        app.groups.update(group.id) { $0.liveUpdates = true }
        let service = app.refreshService(updated: [
            "show": [("old", old, 600, nil), ("fresh", now.addingTimeInterval(-hour), 600, nil)],
        ])
        _ = await service.refreshDueFeeds(reason: .manual)
        XCTAssertEqual(app.queue, [show["fresh"]])

        app.automation.queueNewEpisodes([show["fresh"]])

        XCTAssertEqual(app.queue, [show["fresh"]])
    }

    @MainActor
    func testNothingIsQueuedWithoutALiveUpdatesGroupOrForAnUnknownPodcast() async throws {
        let app = try await Harness.make(self, now: now)
        let show = try await app.follow("show", episodes: [("old", old, 600)])
        let group = app.groups.createGroup(name: "Quiet", podcastGUIDs: [show.guid])!
        let service = app.refreshService(updated: [
            "show": [("old", old, 600, nil), ("fresh", now.addingTimeInterval(-hour), 600, nil)],
        ])
        _ = await service.refreshDueFeeds(reason: .manual)
        XCTAssertTrue(app.queue.isEmpty)

        app.groups.update(group.id) { $0.liveUpdates = true }
        app.automation.queueNewEpisodes([EpisodeID(feedID: FeedID(rawValue: "https://example.com/unknown.xml"), guid: "x")])
        XCTAssertTrue(app.queue.isEmpty)
    }

    // MARK: Pure rules

    @MainActor
    func testLiveUpdatesGroupAdmitsOnlyItsPodcastsEpisodesThatPassItsRules() {
        let feed = FeedID(rawValue: "https://example.com/feed.xml")
        let now = self.now, hour = self.hour
        func candidate(
            _ key: String, duration: TimeInterval? = 300, published: Date? = nil, type: EpisodeType? = nil
        ) -> GroupCandidate<EpisodeID> {
            GroupCandidate(
                item: EpisodeID(feedID: feed, guid: "e"), podcastKey: key,
                publicationDate: published ?? now.addingTimeInterval(-hour), duration: duration,
                isPlayed: false, episodeType: type
            )
        }
        var live = PodcastGroup(name: "Live", podcastGUIDs: ["a"], liveUpdates: true)
        live.rules.filters = GroupEpisodeFilters(
            maximumLength: 600, publishedWithin: .pastDay, skipsTrailersAndBonus: true
        )
        let quiet = PodcastGroup(name: "Quiet", podcastGUIDs: ["b"])

        XCTAssertTrue(GroupAutomation.admits(candidate("a"), groups: [live, quiet], now: now))
        XCTAssertFalse(GroupAutomation.admits(candidate("b"), groups: [live, quiet], now: now))
        XCTAssertFalse(GroupAutomation.admits(candidate("c"), groups: [live, quiet], now: now))
        XCTAssertFalse(GroupAutomation.admits(candidate("a", duration: 900), groups: [live], now: now))
        XCTAssertFalse(GroupAutomation.admits(candidate("a", type: .bonus), groups: [live], now: now))
        XCTAssertFalse(GroupAutomation.admits(
            candidate("a", published: now.addingTimeInterval(-3 * 24 * hour)), groups: [live], now: now
        ))
        // Any admitting group is enough.
        let other = PodcastGroup(name: "Other", podcastGUIDs: ["a"], liveUpdates: true)
        XCTAssertTrue(GroupAutomation.admits(candidate("a", duration: 900), groups: [live, other], now: now))
    }

    @MainActor
    func testKeptFeedsAreThoseOfFollowedPodcastsInGroupsThatKeepThemOnWatch() {
        func stored(_ slug: String) -> StoredPodcast {
            let url = URL(string: "https://example.com/\(slug).xml")!
            return StoredPodcast(
                feedID: FeedID(rawValue: url.absoluteString), requestedURL: url, effectiveURL: url, title: slug,
                author: nil, description: nil, artworkURL: nil, websiteURL: nil, categories: [], copyright: nil,
                podcastGUID: "guid-\(slug)"
            )
        }
        let podcasts = [stored("b"), stored("a"), stored("c")]
        let keeping = PodcastGroup(name: "Keep", podcastGUIDs: ["guid-b", "guid-a", "guid-gone"], keepsOnWatch: true)
        let other = PodcastGroup(name: "Other", podcastGUIDs: ["guid-c"])

        XCTAssertEqual(
            GroupAutomation.keptFeedIDs(groups: [keeping, other], podcasts: podcasts).map(\.rawValue),
            ["https://example.com/a.xml", "https://example.com/b.xml"]
        )
        XCTAssertTrue(GroupAutomation.keptFeedIDs(groups: [other], podcasts: podcasts).isEmpty)
        XCTAssertTrue(GroupAutomation.keptFeedIDs(groups: [], podcasts: podcasts).isEmpty)
    }
}

// MARK: - Fixture

/// A podcast the harness followed. `show["name"]` is the ID of its episode with that name.
private struct Show {
    let slug: String
    let guid: String
    let feedID: FeedID
    subscript(name: String) -> EpisodeID { EpisodeID(feedID: feedID, guid: "\(slug)-\(name)") }
}

private typealias EpisodeSpec = (name: String, published: Date, duration: TimeInterval, type: EpisodeType?)

@MainActor
private struct Harness {
    let store: LibraryStore
    let player: PlayerProxy
    let groups: GroupLibrary
    let automation: GroupAutomation
    let now: Date

    static func make(_ test: XCTestCase, now: Date) async throws -> Harness {
        let store = try await LibraryStore.open(inMemory: true)
        let controller = PlaybackController(library: store, engine: ManualPlaybackEngine())
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let groups = GroupLibrary(defaults: try test.makeIsolatedDefaults())
        let automation = GroupAutomation(groups: groups, library: store, now: { now })
        automation.attach(player: player)
        return Harness(store: store, player: player, groups: groups, automation: automation, now: now)
    }

    var queue: [EpisodeID] { player.queue.map(\.episodeID) }

    private static func url(_ slug: String) -> URL { URL(string: "https://example.com/\(slug).xml")! }

    private static func podcast(_ slug: String, _ episodes: [EpisodeSpec]) -> Podcast {
        Podcast(
            requestedURL: url(slug), effectiveURL: url(slug), title: slug.capitalized,
            episodes: episodes.map {
                Episode(
                    guid: "\(slug)-\($0.name)", title: $0.name,
                    enclosureURL: URL(string: "https://example.com/\(slug)-\($0.name).mp3")!,
                    publicationDate: $0.published, duration: $0.duration, episodeType: $0.type
                )
            }
        )
    }

    func follow(_ slug: String, episodes: [(String, Date, TimeInterval)]) async throws -> Show {
        let specs: [EpisodeSpec] = episodes.map { ($0.0, $0.1, $0.2, nil) }
        let feedID = try await store.followNew(Self.podcast(slug, specs))
        let stored = try XCTUnwrap(store.podcasts.first { $0.feedID == feedID })
        return Show(slug: slug, guid: stored.podcastGUID, feedID: feedID)
    }

    /// A refresh service whose feeds answer with `updated` (by slug) and that hands new episodes to the automation.
    func refreshService(updated: [String: [EpisodeSpec]]) -> FeedRefreshService {
        var answers: [URL: Podcast] = [:]
        for (slug, episodes) in updated { answers[Self.url(slug)] = Self.podcast(slug, episodes) }
        let date = now
        let service = FeedRefreshService(libraryStore: store, now: { date }, fetch: { [answers] url, _, _ in
            guard let podcast = answers[url] else { return .failure(.httpStatus(404), nil) }
            return .modified(podcast, FeedResponseMetadata())
        })
        service.attachGroupAutomation(automation)
        return service
    }
}
