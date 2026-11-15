import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// A podcast the harness followed, its episodes newest first: `show[1]` is the newest.
struct Show {
    let guid: String
    let feedID: FeedID
    let podcast: Podcast
    let episodes: [EpisodeID]
    subscript(number: Int) -> EpisodeID { episodes[number - 1] }
}

/// Followed podcasts Tech (t1…t4), News (n1…n3) and Extra (x1…x3, durations unknown), each episode 100 s long and a
/// day older than the one before. The newest listened episodes are Tech's t3 and News's n2. The player, the groups and
/// the planner are the real ones, over an in-memory library.
@MainActor
struct Harness {
    let store: LibraryStore
    let engine: ManualPlaybackEngine
    let controller: PlaybackController
    let player: PlayerProxy
    let groups: GroupLibrary
    let defaults: UserDefaults
    let planner: UpNextPlanner
    let tech: Show
    let news: Show
    let extra: Show

    static let base = Date(timeIntervalSince1970: 1_780_000_000)

    static func make(
        _ test: XCTestCase, techDurations: [String: TimeInterval] = [:], techTypes: [String: EpisodeType] = [:]
    ) async throws -> Harness {
        let store = try await LibraryStore.open(inMemory: true)
        func follow(_ slug: String, count: Int, duration: TimeInterval?,
                    durations: [String: TimeInterval] = [:], types: [String: EpisodeType] = [:]) async throws -> Show {
            let url = URL(string: "https://example.com/\(slug).xml")!
            let guids = (1...count).map { "\(slug.prefix(1))\($0)" }
            let podcast = Podcast(
                requestedURL: url, effectiveURL: url, title: slug.capitalized,
                episodes: guids.enumerated().map { index, guid in
                    Episode(
                        guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                        publicationDate: base.addingTimeInterval(-Double(index + 1) * 86_400),
                        duration: durations[guid] ?? duration, episodeType: types[guid]
                    )
                }
            )
            let feedID = try await store.followNew(podcast)
            let stored = try XCTUnwrap(store.podcasts.first { $0.feedID == feedID })
            return Show(
                guid: stored.podcastGUID, feedID: feedID, podcast: podcast,
                episodes: guids.map { EpisodeID(feedID: feedID, guid: $0) }
            )
        }
        let tech = try await follow("tech", count: 4, duration: 100, durations: techDurations, types: techTypes)
        let news = try await follow("news", count: 3, duration: 100)
        let extra = try await follow("extra", count: 3, duration: nil)
        try await store.setPlayed(tech[3], isPlayed: true)
        try await store.setPlayed(news[2], isPlayed: true)

        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let defaults = try test.makeIsolatedDefaults()
        let groups = GroupLibrary(defaults: defaults)
        let planner = UpNextPlanner(groups: groups, library: store, now: { base })
        planner.attach(player: player, controller: controller)
        return Harness(
            store: store, engine: engine, controller: controller, player: player, groups: groups,
            defaults: defaults, planner: planner, tech: tech, news: news, extra: extra
        )
    }

    var queue: [EpisodeID] { player.queue.map(\.episodeID) }

    /// Tech as the only plan group with News's n1 waiting outside it, playing from t1.
    func playTechPlan(afterPlan: AfterPlan) async throws {
        let group = groups.createGroup(name: "Tech", podcastGUIDs: [tech.guid])!
        planner.addToPlan(group.id)
        player.addToQueue(news[1])
        planner.setAfterPlan(afterPlan)
        // Playing everything else, Extra's newest joins behind the listener's own.
        XCTAssertEqual(queue, [tech[1], tech[2], news[1]] + (afterPlan == .playEverythingElse ? [extra[1]] : []))
        player.playQueued(tech[1])
    }

    /// The engine reports the end of the current episode.
    func endCurrentEpisode() {
        engine.emitPrepared(duration: 100)
        engine.emitEnded(position: 100)
    }

    /// A feed refresh that adds one 100 s episode, `daysAfterBase` after the harness's base date, to `show`: the
    /// store commits it, and the planner is told, as the refresh service does.
    @discardableResult
    func refresh(_ show: Show, adding guid: String, daysAfterBase: Double) async throws -> EpisodeID {
        try await refresh(show, adding: [(guid, daysAfterBase)])[0]
    }

    /// The same refresh, adding several episodes at once.
    @discardableResult
    func refresh(_ show: Show, adding added: [(guid: String, daysAfterBase: Double)]) async throws -> [EpisodeID] {
        let new = added.map { guid, days in
            Episode(
                guid: guid, title: guid, enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
                publicationDate: Self.base.addingTimeInterval(days * 86_400), duration: 100
            )
        }
        let updated = Podcast(
            requestedURL: show.podcast.requestedURL, effectiveURL: show.podcast.effectiveURL,
            title: show.podcast.title, episodes: new + show.podcast.episodes
        )
        try await store.commitFeedRefresh(
            feedID: show.feedID, outcome: .modified(updated, FeedResponseMetadata()), at: Self.base,
            alertsAuthorized: false
        )
        planner.feedCommitted()
        planner.reconcile()
        return added.map { EpisodeID(feedID: show.feedID, guid: $0.guid) }
    }
}
