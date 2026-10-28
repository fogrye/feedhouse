import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// What the Watch downloads for the feeds the iPhone's groups keep on it, and what it removes again.
final class CompanionKeptDownloadsTests: XCTestCase {
    private let kept = FeedID(rawValue: "https://example.com/kept.xml")
    private let other = FeedID(rawValue: "https://example.com/other.xml")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    func testWantsTheNewestTwoUnplayedEpisodesOfEachKeptFeed() {
        let second = FeedID(rawValue: "https://example.com/second.xml")
        let episodes = [
            episode("k1", published: -1), episode("k2", published: -2), episode("k3", published: -3),
            episode("kPlayed", published: -0.5, played: true),
            episode("s1", feed: second, published: -5), episode("s2", feed: second, published: -6),
            episode("s3", feed: second, published: -7),
            episode("o1", feed: other, published: 0),
        ]

        let wanted = CompanionKeptDownloads.wantedEpisodes(keptFeeds: [kept, second], episodes: episodes)

        XCTAssertEqual(wanted.map(\.guid), ["k1", "k2", "s1", "s2"])
        XCTAssertTrue(CompanionKeptDownloads.wantedEpisodes(keptFeeds: [], episodes: episodes).isEmpty)
    }

    func testStartsOnlyWhatTheWatchDoesNotHoldOrDownloadYet() {
        let episodes = [
            episode("k1", published: -1, downloaded: true),
            episode("k2", published: -2),
            episode("k3", published: -3),
        ]

        let plan = CompanionKeptDownloads.plan(
            keptFeeds: [kept], episodes: episodes, inFlight: [], owned: [], current: nil
        )
        XCTAssertEqual(plan.download.map(\.guid), ["k2"])
        // k1 was the listener's own download: the plan doesn't claim it, so it never removes it.
        XCTAssertEqual(plan.owned, [id("k2")])
        XCTAssertTrue(plan.remove.isEmpty)

        let underway = CompanionKeptDownloads.plan(
            keptFeeds: [kept], episodes: episodes, inFlight: [id("k2")], owned: [id("k2")], current: nil
        )
        XCTAssertTrue(underway.download.isEmpty)
        XCTAssertEqual(underway.owned, [id("k2")])
    }

    func testRemovesItsOwnDownloadsOncePlayedPushedOutOrNoLongerKept() {
        let owned: Set<EpisodeID> = [id("played"), id("pushedOut"), id("stays"), id("unkept", feed: other)]
        let episodes = [
            episode("new", published: -0.5, downloaded: true),
            episode("stays", published: -1, downloaded: true),
            episode("played", published: -2, downloaded: true, played: true),
            episode("pushedOut", published: -3, downloaded: true),
            episode("listenerOwn", published: -4, downloaded: true, played: true),
            episode("unkept", feed: other, published: -1, downloaded: true),
        ]

        let plan = CompanionKeptDownloads.plan(
            keptFeeds: [kept], episodes: episodes, inFlight: [], owned: owned, current: nil
        )

        XCTAssertEqual(Set(plan.remove), [id("played"), id("pushedOut"), id("unkept", feed: other)])
        XCTAssertEqual(plan.owned, [id("stays")])
        XCTAssertTrue(plan.download.isEmpty)

        // With no feed kept any more, everything it made goes, and only that.
        let cleared = CompanionKeptDownloads.plan(
            keptFeeds: [], episodes: episodes, inFlight: [], owned: owned.union([id("stays")]), current: nil
        )
        XCTAssertEqual(Set(cleared.remove), owned)
        XCTAssertTrue(cleared.owned.isEmpty)
        XCTAssertTrue(cleared.download.isEmpty)
    }

    func testForgetsOwnedDownloadsThatAreGoneAndKeepsThePlayingOne() {
        let episodes = [
            episode("playingNow", published: -2, downloaded: true, played: true),
            episode("k1", published: -1),
        ]

        let plan = CompanionKeptDownloads.plan(
            keptFeeds: [kept], episodes: episodes, inFlight: [],
            owned: [id("playingNow"), id("removedByListener"), id("pruned")], current: id("playingNow")
        )

        // The playing episode waits for the next plan; the two that no longer exist stop being tracked.
        XCTAssertTrue(plan.remove.isEmpty)
        XCTAssertEqual(plan.owned, [id("playingNow"), id("k1")])
        XCTAssertEqual(plan.download.map(\.guid), ["k1"])
    }

    func testRemovesAnInFlightDownloadOfAnEpisodeNoLongerWanted() {
        let episodes = [episode("k1", published: -1, played: true)]

        let plan = CompanionKeptDownloads.plan(
            keptFeeds: [kept], episodes: episodes, inFlight: [id("k1")], owned: [id("k1")], current: nil
        )

        XCTAssertEqual(plan.remove, [id("k1")])
        XCTAssertTrue(plan.owned.isEmpty)
    }

    private func id(_ guid: String, feed: FeedID? = nil) -> EpisodeID {
        EpisodeID(feedID: feed ?? kept, guid: guid)
    }

    /// `published` is in days from now.
    private func episode(
        _ guid: String, feed: FeedID? = nil, published: Double = 0, downloaded: Bool = false, played: Bool = false
    ) -> StoredEpisode {
        StoredEpisode(
            id: id(guid, feed: feed),
            title: guid,
            author: nil,
            enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
            publicationDate: now.addingTimeInterval(published * day),
            duration: 60,
            artworkURL: nil,
            progress: 0,
            listening: ListeningState(
                passID: UUID(), furthestPosition: played ? 60 : 0, isPlayed: played,
                completedAt: played ? now : nil
            ),
            controlRevision: 0,
            lastListenedAt: nil,
            download: downloaded ? DownloadMetadata(relativePath: "files/\(guid).mp3", byteCount: 10) : nil,
            chaptersData: nil
        )
    }
}
