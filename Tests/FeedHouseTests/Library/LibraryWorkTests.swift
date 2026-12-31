import Foundation
import FeedHouseCore
import XCTest
import SwiftData
@testable import FeedHouse

/// Work a write does must not grow with the library: no full rebuilds and only the rows it touches.
final class LibraryWorkTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func podcast(_ slug: String, guids: [String]) -> Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/\(slug).xml")!,
            effectiveURL: URL(string: "https://example.com/\(slug).xml")!,
            title: slug,
            // Dates follow the guid, not the position, so prepending an episode leaves the others unchanged.
            episodes: guids.map { guid in
                let day = Int(guid.dropFirst()).map(Double.init) ?? -1
                return Episode(guid: guid, title: "Episode \(guid)", description: "Notes for \(guid)",
                               enclosureURL: URL(string: "https://example.com/\(slug)/\(guid).mp3")!,
                               publicationDate: start.addingTimeInterval(-day * 86_400), duration: 600)
            }
        )
    }

    @MainActor
    private func library(episodes: Int) async throws -> (LibraryStore, FeedID) {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast("big", guids: (0..<episodes).map { "e\($0)" }))
        let feedID = try XCTUnwrap(outcome.newFeedID, "not followed")
        _ = try await store.follow(podcast("other", guids: (0..<episodes).map { "o\($0)" }))
        await store.resetWork()
        return (store, feedID)
    }

    @MainActor
    func testEverydayWritesPatchTheSnapshotAndReadOnlyTheirRows() async throws {
        let (store, feedID) = try await library(episodes: 400)
        let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e3"))
        let token = try XCTUnwrap(selected).token
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: token, position: 30, mediaDuration: 600, occurredAt: start, reason: .periodic
        ), metadata: PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)).value
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e7"), isPlayed: true)
        try await store.setQueue([EpisodeID(feedID: feedID, guid: "e9"), EpisodeID(feedID: feedID, guid: "e11")])
        try await store.recordDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"), relativePath: "d/e12", byteCount: 1)
        try await store.notificationsChanged(true, for: feedID)
        let work = await store.work()
        XCTAssertEqual(work.snapshotRebuilds, 0)
        // Six writes over 800 episodes: each reads a handful of rows, never a whole table.
        XCTAssertLessThan(work.episodeRowsFetched, 60)
        XCTAssertLessThan(work.savedModels, 40)
    }

    /// Moving the paused episode to where it went on elsewhere is one row, and none when it is already there.
    @MainActor
    func testMovingTheSessionWritesOneRowOnce() async throws {
        let (store, feedID) = try await library(episodes: 300)
        let episodeID = EpisodeID(feedID: feedID, guid: "e3")
        _ = try await store.selectPlaybackEpisode(episodeID)
        await store.resetWork()

        try await store.moveSession(of: episodeID, to: 120)
        let moved = await store.work()
        XCTAssertEqual(store.session.position, 120)
        XCTAssertEqual(moved.snapshotRebuilds, 0)
        XCTAssertEqual(moved.savedModels, 1)

        await store.resetWork()
        try await store.moveSession(of: episodeID, to: 120)
        try await store.moveSession(of: EpisodeID(feedID: feedID, guid: "e4"), to: 60)
        let again = await store.work()
        XCTAssertEqual(again.savedModels, 0)
        XCTAssertEqual(store.session.position, 120)
    }

    /// Many finished episodes newer than the started one don't hide it, and are read a page at a time, not one by one.
    @MainActor
    func testFindingTheNewestRemotePlayFetchesAFixedNumberOfTimes() async throws {
        let (store, feedID) = try await library(episodes: 200)
        let generation = UUID()
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(serverURL: URL(string: "https://sync.example.com")!, username: "u",
                                                deviceID: "phone"),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: GPodderServerKind.standard.rawValue, actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1), activeEpisodeID: nil, at: start
        )
        let time = Int(start.timeIntervalSince1970)
        try await store.commitRemoteEpisodeActions(
            (0..<150).map { index in
                GPodderEpisodeAction(
                    podcast: "https://example.com/big.xml", episode: "https://example.com/big/e\(index).mp3",
                    guid: "e\(index)", action: "play", timestamp: time - index,
                    position: index == 149 ? 100 : 600, started: 0, total: 600
                )
            },
            cursor: 2, responseServerTime: start, pulledAt: start, isFullPull: false, activeEpisodeID: nil,
            expectedGeneration: generation
        )
        await store.resetWork()

        let play = try await store.newestRemotePlay(after: start.addingTimeInterval(-3_600))

        XCTAssertEqual(play?.episodeID, EpisodeID(feedID: feedID, guid: "e149"))
        let work = await store.work()
        // The account, this device's newest play, and two pages of actions with their episodes.
        XCTAssertLessThanOrEqual(work.fetchCalls, 6)
        XCTAssertLessThanOrEqual(work.episodeRowsFetched, 2)
    }

    @MainActor
    func testRefreshThatAddsAnEpisodeWritesOnlyTheNewRow() async throws {
        let (store, feedID) = try await library(episodes: 300)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(podcast("big", guids: (0..<300).map { "e\($0)" }), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast("big", guids: ["new"] + (0..<300).map { "e\($0)" }), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        let work = await store.work()
        XCTAssertEqual(work.snapshotRebuilds, 0)
        XCTAssertLessThan(work.savedModels, 10)
    }

    /// Playing a previewed podcast stores it once, as a patch; previewing it again writes nothing.
    @MainActor
    func testStoringAPreviewPatchesTheSnapshotAndAgainWritesNothing() async throws {
        let (store, _) = try await library(episodes: 300)
        let preview = podcast("preview", guids: (0..<50).map { "p\($0)" })
        let feedID = try await store.storePreview(preview)
        let first = await store.work()
        XCTAssertEqual(first.snapshotRebuilds, 0)
        await store.resetWork()

        let previewedAgain = try await store.storePreview(preview)
        XCTAssertEqual(previewedAgain, feedID)
        let again = await store.work()
        XCTAssertEqual(again.snapshotRebuilds, 0)
        XCTAssertEqual(again.savedModels, 0)
    }

    /// An unchanged feed whose episodes carry chapters and transcript links rewrites none of them.
    @MainActor
    func testUnchangedRefreshWithChaptersWritesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("big", guids: (0..<40).map { "e\($0)" })
        let link = TranscriptLink(url: URL(string: "https://example.com/t.vtt")!, mimeType: "text/vtt", language: "en")
        let feed = Podcast(
            requestedURL: plain.requestedURL, effectiveURL: plain.effectiveURL, title: plain.title,
            episodes: plain.episodes.map { episode in
                Episode(guid: episode.guid, title: episode.title, description: episode.description,
                        enclosureURL: episode.enclosureURL, publicationDate: episode.publicationDate,
                        duration: episode.duration,
                        chapters: [Chapter(title: "Intro", startTime: 0), Chapter(title: "Talk", startTime: 60)],
                        transcripts: [link], episodeType: .bonus)
            }
        )
        let outcome = try await store.follow(feed)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        let work = await store.work()
        // The podcast record's check dates change; no episode does.
        XCTAssertLessThanOrEqual(work.savedModels, 1)
    }

    /// A show of a proxy source is refreshed like any other: an unchanged feed rewrites nothing.
    @MainActor
    func testUnchangedRefreshWithAProviderWritesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("sourced", guids: (0..<40).map { "e\($0)" })
        let address = proxied("https://videos.example.com/channel/1")
        let feed = Podcast(requestedURL: address, effectiveURL: address, title: plain.title,
                           provider: "videos", episodes: plain.episodes)
        let outcome = try await store.follow(feed)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let refresh = FeedRefreshCommitOutcome.modified(feed, FeedResponseMetadata())
        _ = try await store.commitFeedRefresh(feedID: feedID, outcome: refresh, at: start, alertsAuthorized: false)
        await store.resetWork()
        _ = try await store.commitFeedRefresh(feedID: feedID, outcome: refresh, at: start, alertsAuthorized: false)
        let work = await store.work()
        XCTAssertEqual(work.savedEpisodeRows, 0)
        XCTAssertLessThanOrEqual(work.savedModels, 1)
        XCTAssertEqual(store.podcast(feedID: feedID)?.provider, "videos")
    }

    /// An identical refresh of episodes that carry an `episodeType` rewrites none of them.
    @MainActor
    func testUnchangedRefreshWithEpisodeTypesWritesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("typed", guids: (0..<40).map { "e\($0)" })
        let feed = Podcast(
            requestedURL: plain.requestedURL, effectiveURL: plain.effectiveURL, title: plain.title,
            episodes: plain.episodes.enumerated().map { index, episode in
                Episode(guid: episode.guid, title: episode.title, description: episode.description,
                        enclosureURL: episode.enclosureURL, publicationDate: episode.publicationDate,
                        duration: episode.duration, episodeType: index.isMultiple(of: 2) ? .trailer : .full)
            }
        )
        let outcome = try await store.follow(feed)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        XCTAssertEqual(store.allEpisodes.filter { $0.episodeType == .trailer }.count, 20)
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        let work = await store.work()
        XCTAssertEqual(work.savedEpisodeRows, 0)
    }

    /// A refresh that brings an episode's segments URL stores it, and an identical refresh writes nothing.
    @MainActor
    func testRefreshStoresTheSegmentsURLAndAnIdenticalOneWritesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("segmented", guids: (0..<10).map { "e\($0)" })
        let outcome = try await store.follow(plain)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        XCTAssertTrue(store.allEpisodes.allSatisfy { $0.segmentsURL == nil })
        let feed = Podcast(
            requestedURL: plain.requestedURL, effectiveURL: plain.effectiveURL, title: plain.title,
            episodes: plain.episodes.map { episode in
                Episode(guid: episode.guid, title: episode.title, description: episode.description,
                        enclosureURL: episode.enclosureURL, publicationDate: episode.publicationDate,
                        duration: episode.duration,
                        segmentsURL: URL(string: "https://example.com/segments/\(episode.guid).json"))
            }
        )
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        XCTAssertEqual(
            store.allEpisodes.compactMap(\.segmentsURL).count, 10
        )
        XCTAssertEqual(
            store.episode(id: EpisodeID(feedID: feedID, guid: "e3"))?.segmentsURL,
            URL(string: "https://example.com/segments/e3.json")
        )
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        let work = await store.work()
        XCTAssertEqual(work.savedEpisodeRows, 0)
    }

    /// A refresh that brings an episode's chapters URL stores it, and an identical refresh writes nothing.
    @MainActor
    func testRefreshStoresTheChaptersURLAndAnIdenticalOneWritesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("chaptered", guids: (0..<10).map { "e\($0)" })
        let outcome = try await store.follow(plain)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        XCTAssertTrue(store.allEpisodes.allSatisfy { $0.chaptersURL == nil })
        let feed = Podcast(
            requestedURL: plain.requestedURL, effectiveURL: plain.effectiveURL, title: plain.title,
            episodes: plain.episodes.map { episode in
                Episode(guid: episode.guid, title: episode.title, description: episode.description,
                        enclosureURL: episode.enclosureURL, publicationDate: episode.publicationDate,
                        duration: episode.duration,
                        chaptersURL: URL(string: "https://example.com/chapters/\(episode.guid).json"))
            }
        )
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        XCTAssertEqual(store.allEpisodes.compactMap(\.chaptersURL).count, 10)
        XCTAssertEqual(
            store.episode(id: EpisodeID(feedID: feedID, guid: "e3"))?.chaptersURL,
            URL(string: "https://example.com/chapters/e3.json")
        )
        await store.resetWork()
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        let work = await store.work()
        XCTAssertEqual(work.savedEpisodeRows, 0)
    }

    /// A synced action waiting on a podcast the library doesn't have must not make each feed refresh index every
    /// episode: on a cold start that held the one transaction queue for seconds, and show notes waited behind it.
    @MainActor
    func testRefreshWithAWaitingRemoteActionReadsOnlyItsOwnFeed() async throws {
        let (store, feedID) = try await library(episodes: 300)
        let feed = podcast("big", guids: (0..<300).map { "e\($0)" })
        func refresh() async throws -> LibraryWork {
            await store.resetWork()
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
            )
            return await store.work()
        }
        let unsynced = try await refresh()
        let generation = UUID()
        let waiting = GPodderEpisodeAction(
            podcast: "https://example.net/elsewhere.xml", episode: "https://example.net/elsewhere/e.mp3",
            guid: "elsewhere", action: "play", timestamp: Int(start.timeIntervalSince1970),
            position: 30, started: 0, total: 600
        )
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!, username: "listener", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [waiting], serverTimestamp: 1, responseServerTime: start),
            activeEpisodeID: nil, at: start
        )
        let synced = try await refresh()
        // At most this feed's 300 rows more; the other feed's 300 stay unread.
        XCTAssertLessThanOrEqual(synced.episodeRowsFetched, unsynced.episodeRowsFetched + 300)
    }

    /// Played episodes don't each look up their pending sync completions: a refresh of a listened-through feed
    /// does the same fetches as one nobody has played.
    @MainActor
    func testRefreshOfAPlayedFeedDoesNotFetchPerEpisode() async throws {
        let (store, feedID) = try await library(episodes: 100)
        let feed = podcast("big", guids: (0..<100).map { "e\($0)" })
        func refresh() async throws -> LibraryWork {
            await store.resetWork()
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
            )
            return await store.work()
        }
        let unplayed = try await refresh()
        for index in 0..<100 { try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e\(index)"), isPlayed: true) }
        let played = try await refresh()
        XCTAssertLessThanOrEqual(played.fetchCalls, unplayed.fetchCalls + 1)
        XCTAssertEqual(played.episodeRowsFetched, unplayed.episodeRowsFetched)
    }

    @MainActor
    func testUnlistenedRecentFollowsTheNewestListenedEpisode() async throws {
        let (store, feedID) = try await library(episodes: 6)
        func id(_ guid: String) -> EpisodeID { EpisodeID(feedID: feedID, guid: guid) }
        // Nothing listened to: only the newest episode.
        XCTAssertEqual(store.feedSummaries[feedID]?.unlistenedRecent, [id("e0")])
        try await store.setPlayed(id("e3"), isPlayed: true)
        try await store.setQueue([id("e1")])
        // Queued e1 counts; e4 and e5 are older than the listened e3.
        XCTAssertEqual(store.feedSummaries[feedID]?.unlistenedRecent, [id("e0"), id("e1"), id("e2")])
        XCTAssertEqual(store.feedSummaries[feedID]?.new, 2)
        // A feed that isn't followed contributes nothing.
        let unfollowed = RecentEpisodes(podcasts: [], episodes: store.allEpisodes, session: store.session)
        XCTAssertEqual(unfollowed.summaries[feedID]?.unlistenedRecent, [])
    }

    /// Episodes a feed stops listing follow its current ones, keep their order and don't mix in.
    @MainActor
    func testEpisodesDroppedFromAFeedFollowItsCurrentOnes() async throws {
        let (store, feedID) = try await library(episodes: 6)
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(podcast("big", guids: ["n0", "e0", "e1", "e2"]), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        let order = store.allEpisodes.filter { $0.id.feedID == feedID }.map(\.id.guid)
        XCTAssertEqual(order, ["n0", "e0", "e1", "e2", "e3", "e4", "e5"])
    }

    // MARK: Work independent of library size

    /// Runs `body` on the same 40-episode feed in a library whose other podcast has 20 episodes and in one where
    /// it has 600. `body` resets the counters right before the write it measures. The write must fetch the same
    /// rows and save the same records in both, never rebuild the snapshot, and stay under small fixed bounds.
    @MainActor
    private func assertWorkIndependentOfLibrarySize(
        maxFetchCalls: Int = 20, maxSavedModels: Int = 10,
        file: StaticString = #filePath, line: UInt = #line,
        _ body: (LibraryStore, FeedID) async throws -> Void
    ) async throws {
        var results: [LibraryWork] = []
        for otherEpisodes in [20, 600] {
            let store = try await LibraryStore.open(inMemory: true)
            let outcome = try await store.follow(podcast("big", guids: (0..<40).map { "e\($0)" }))
            guard case let .followed(feedID) = outcome else { return XCTFail("not followed", file: file, line: line) }
            _ = try await store.follow(podcast("other", guids: (0..<otherEpisodes).map { "o\($0)" }))
            try await body(store, feedID)
            results.append(await store.work())
        }
        let (small, large) = (results[0], results[1])
        XCTAssertEqual(large.snapshotRebuilds, 0, "rebuilt the snapshot", file: file, line: line)
        XCTAssertEqual(large.fetchCalls, small.fetchCalls, "fetches grow with the library", file: file, line: line)
        XCTAssertEqual(large.rowsFetched, small.rowsFetched, "rows read grow with the library", file: file, line: line)
        XCTAssertEqual(large.savedModels, small.savedModels, "saves grow with the library", file: file, line: line)
        XCTAssertLessThanOrEqual(large.fetchCalls, maxFetchCalls, "too many fetches", file: file, line: line)
        XCTAssertLessThanOrEqual(large.savedModels, maxSavedModels, "too many records saved", file: file, line: line)
    }

    private let noMetadata = PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)

    @MainActor
    func testSelectingAnEpisode() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            _ = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e3"))
        }
    }

    @MainActor
    func testBeginningAListeningPass() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            _ = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e3"))
            await store.resetWork()
            _ = try await store.beginListeningPass(EpisodeID(feedID: feedID, guid: "e3"), at: self.start)
        }
    }

    @MainActor
    func testPeriodicAndPauseCheckpoints() async throws {
        for reason in [PlaybackCheckpointReason.periodic, .pause] {
            try await assertWorkIndependentOfLibrarySize { store, feedID in
                let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e3"))
                let token = try XCTUnwrap(selected).token
                await store.resetWork()
                try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
                    token: token, position: 30, mediaDuration: 600, occurredAt: self.start, reason: reason
                ), metadata: self.noMetadata).value
            }
        }
    }

    @MainActor
    func testRecordingMediaDuration() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            try await store.recordMediaDuration(601, for: EpisodeID(feedID: feedID, guid: "e3"))
        }
    }

    @MainActor
    func testMarkingPlayed() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e7"), isPlayed: true)
        }
    }

    @MainActor
    func testEditingTheQueueAndPlaybackMetadata() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            try await store.setQueue([EpisodeID(feedID: feedID, guid: "e9")])
            await store.resetWork()
            try await store.setQueue([EpisodeID(feedID: feedID, guid: "e9"), EpisodeID(feedID: feedID, guid: "e11")])
            try await store.enqueuePlaybackMetadata(PlaybackSessionMetadata(
                queue: [EpisodeID(feedID: feedID, guid: "e11")], rate: 1.5, sleepDeadline: nil, sleepEndEpisode: nil
            )).value
        }
    }

    @MainActor
    func testRecordingAndRemovingADownload() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            try await store.recordDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"), relativePath: "d/e12", byteCount: 1)
            try await store.removeDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"))
        }
    }

    /// With a standard sync account a transition also queues a file action; that stays bounded.
    @MainActor
    func testRecordingAndRemovingADownloadWithASyncAccount() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            let generation = UUID()
            _ = try await store.commitSyncBaseline(
                configuration: GPodderConfiguration(
                    serverURL: URL(string: "https://sync.example.com")!, username: "listener", deviceID: "phone"
                ),
                generation: generation, credentialKey: "account.\(generation.uuidString).secret",
                serverKindRaw: "standard", actionCursorSupported: true,
                subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
                actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
                activeEpisodeID: nil, at: self.start
            )
            await store.resetWork()
            try await store.recordDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"), relativePath: "d/e12", byteCount: 1)
            try await store.removeDownload(episodeID: EpisodeID(feedID: feedID, guid: "e12"))
        }
    }

    @MainActor
    func testStoringGeneratedChapters() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            let episodeID = EpisodeID(feedID: feedID, guid: "e12")
            await store.resetWork()
            try await store.setGeneratedChapters([Chapter(title: "Intro", startTime: 0)], origin: .openingWords,
                                                 for: episodeID)
            // The same chapters again change nothing.
            try await store.setGeneratedChapters([Chapter(title: "Intro", startTime: 0)], origin: .openingWords,
                                                 for: episodeID)
            // Made again by a cloud model, only the origin changes.
            try await store.setGeneratedChapters([Chapter(title: "Intro", startTime: 0)], origin: .cloud(model: "m"),
                                                 for: episodeID)
        }
    }

    @MainActor
    func testTogglingAlerts() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            try await store.notificationsChanged(true, for: feedID)
            try await store.notificationsChanged(false, for: feedID)
        }
    }

    @MainActor
    func testFeedChecks() async throws {
        let big = podcast("big", guids: (0..<40).map { "e\($0)" })
        let grown = podcast("big", guids: ["new"] + (0..<40).map { "e\($0)" })
        try await assertWorkIndependentOfLibrarySize(maxSavedModels: 3) { store, feedID in
            await store.resetWork()
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .notModified(FeedResponseMetadata()), at: self.start, alertsAuthorized: false
            )
        }
        try await assertWorkIndependentOfLibrarySize(maxSavedModels: 3) { store, feedID in
            await store.resetWork()
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .modified(big, FeedResponseMetadata()), at: self.start, alertsAuthorized: false
            )
        }
        try await assertWorkIndependentOfLibrarySize(maxSavedModels: 6) { store, feedID in
            await store.resetWork()
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .modified(grown, FeedResponseMetadata()), at: self.start,
                alertsAuthorized: true, notificationsEnabled: true
            )
            _ = try await store.pendingNotificationCandidates(enabledFeeds: [feedID])
        }
    }

    /// The library in memory leaves show notes out; screens read them by key, and search one feed's.
    @MainActor
    func testShowNotesAreReadFromTheDatabase() async throws {
        let (store, feedID) = try await library(episodes: 20)
        let notes = await store.episodeNotes(id: EpisodeID(feedID: feedID, guid: "e7"))
        XCTAssertEqual(notes, "Notes for e7")
        let matches = await store.episodeIDs(in: feedID, notesContaining: "NOTES FOR E1")
        XCTAssertEqual(matches, Set((["e1"] + (10..<20).map { "e\($0)" }).map { EpisodeID(feedID: feedID, guid: $0) }))
    }

    @MainActor
    func testReadingShowNotes() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            _ = await store.episodeNotes(id: EpisodeID(feedID: feedID, guid: "e3"))
            _ = await store.episodeIDs(in: feedID, notesContaining: "e3")
        }
    }

    @MainActor
    func testUnfollowing() async throws {
        try await assertWorkIndependentOfLibrarySize { store, feedID in
            await store.resetWork()
            try await store.unfollow(feedID: feedID)
        }
    }

    /// The iPhone reads each followed feed's newest episodes by a limited fetch, never a whole feed.
    @MainActor
    func testBuildingTheWatchCatalog() async throws {
        try await assertWorkIndependentOfLibrarySize { store, _ in
            await store.resetWork()
            _ = try await store.companionCatalog(perFeed: 10)
        }
    }

    @MainActor
    func testImportingTheWatchCatalog() async throws {
        let phone = try await LibraryStore.open(inMemory: true)
        _ = try await phone.follow(podcast("fresh", guids: (0..<40).map { "f\($0)" }))
        let catalog = try await phone.companionCatalog(perFeed: 10)
        // One transaction follows a podcast and unfollows the two the catalog leaves out.
        try await assertWorkIndependentOfLibrarySize(maxFetchCalls: 30, maxSavedModels: 40) { watch, _ in
            await watch.resetWork()
            try await watch.importCompanionCatalog(catalog, activeEpisodeID: nil)
        }
    }

    /// The watch keeps the iPhone's feed ID, so episode IDs match on both; an unchanged catalog writes nothing.
    @MainActor
    func testWatchCatalogKeepsTheIPhoneFeedIDAndAnUnchangedOneSavesNothing() async throws {
        let phone = try await LibraryStore.open(inMemory: true)
        let followed = try await phone.follow(podcast("big", guids: (0..<40).map { "e\($0)" }))
        let feedID = try XCTUnwrap(followed.newFeedID)
        let catalog = try await phone.companionCatalog(perFeed: 10)
        let watch = try await LibraryStore.open(inMemory: true)
        try await watch.importCompanionCatalog(catalog, activeEpisodeID: nil)
        XCTAssertEqual(watch.podcasts.map(\.feedID), [feedID])
        XCTAssertEqual(Set(watch.allEpisodes.map(\.id.guid)), Set((0..<10).map { "e\($0)" }))
        await watch.resetWork()
        try await watch.importCompanionCatalog(catalog, activeEpisodeID: nil)
        let work = await watch.work()
        XCTAssertEqual(work.savedModels, 0)
        XCTAssertEqual(work.snapshotRebuilds, 0)
    }

    /// Pruning removes what fell out of the window but keeps every episode the listener still needs, and what
    /// the store publishes agrees with what a reopened store loads.
    @MainActor
    func testPruningKeepsTheWindowAndProtectedEpisodesAndASecondPruneSavesNothing() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let store = try await LibraryStore.open(storeURL: storeURL)
        let followed = try await store.follow(podcast("big", guids: (0..<12).map { "e\($0)" }))
        let feedID = try XCTUnwrap(followed.newFeedID)
        let other = try await store.follow(podcast("other", guids: (0..<5).map { "o\($0)" }))
        let otherID = try XCTUnwrap(other.newFeedID)
        func id(_ guid: String) -> EpisodeID { EpisodeID(feedID: feedID, guid: guid) }
        // e3 is downloaded, e4 current, e5 queued, e6 active, e7 started and not played, e8 played.
        try await store.recordDownload(episodeID: id("e3"), relativePath: "d/e3", byteCount: 1)
        let started = try await store.selectPlaybackEpisode(id("e7"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(started).token, position: 30, mediaDuration: 600, occurredAt: start, reason: .pause
        ), metadata: noMetadata).value
        try await store.setPlayed(id("e8"), isPlayed: true)
        _ = try await store.selectPlaybackEpisode(id("e4"))
        try await store.setQueue([id("e5")])

        let window: Set<EpisodeID> = [id("e0"), id("e1"), id("e2"), EpisodeID(feedID: otherID, guid: "o0")]
        let removed = try await store.pruneEpisodes(keeping: window, activeEpisodeID: id("e6"))

        let kept = Set(["e0", "e1", "e2", "e3", "e4", "e5", "e6", "e7"].map(id))
            .union([EpisodeID(feedID: otherID, guid: "o0")])
        XCTAssertEqual(removed, 12 + 5 - kept.count)
        XCTAssertEqual(Set(store.allEpisodes.map(\.id)), kept)
        XCTAssertEqual(Set(store.snapshot.episodes.map(\.id)), kept)
        XCTAssertNil(store.episode(id: id("e8")))
        XCTAssertNil(store.episode(id: EpisodeID(feedID: otherID, guid: "o1")))
        XCTAssertNotNil(store.episode(id: id("e7")))
        XCTAssertEqual(store.session.current, id("e4"))
        XCTAssertEqual(store.session.queue, [id("e5")])
        XCTAssertEqual(store.downloads.keys.sorted { $0.guid < $1.guid }, [id("e3")])

        await store.flushPersistence()
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(Set(reopened.allEpisodes.map(\.id)), kept)
        XCTAssertEqual(reopened.allEpisodes.map(\.id), store.allEpisodes.map(\.id))
        XCTAssertEqual(reopened.session.current, id("e4"))

        let revision = store.snapshotRevision
        await store.resetWork()
        let again = try await store.pruneEpisodes(keeping: window, activeEpisodeID: id("e6"))
        let work = await store.work()
        XCTAssertEqual(again, 0)
        XCTAssertEqual(work.savedModels, 0)
        XCTAssertEqual(work.snapshotRebuilds, 0)
        XCTAssertEqual(store.snapshotRevision, revision)
    }

    /// Podcasts that aren't followed keep only what the listener touched, and a podcast that was only previewed
    /// goes once nothing of it is left.
    @MainActor
    func testPurgingUnfollowedKeepsTouchedEpisodesAndASecondPurgeSavesNothing() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let store = try await LibraryStore.open(storeURL: storeURL)
        let big = try await store.follow(podcast("big", guids: (0..<12).map { "e\($0)" }))
        let bigID = try XCTUnwrap(big.newFeedID)
        let gone = try await store.follow(podcast("gone", guids: (0..<6).map { "g\($0)" }))
        let goneID = try XCTUnwrap(gone.newFeedID)
        let seenID = try await store.storePreview(podcast("seen", guids: ["s0", "s1", "s2"]))
        func g(_ guid: String) -> EpisodeID { EpisodeID(feedID: goneID, guid: guid) }
        // g0 is downloaded, g1 played, g2 queued, g3 started and paused, g4 and g5 untouched.
        try await store.recordDownload(episodeID: g("g0"), relativePath: "d/g0", byteCount: 1)
        try await store.setPlayed(g("g1"), isPlayed: true)
        let started = try await store.selectPlaybackEpisode(g("g3"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(started).token, position: 30, mediaDuration: 600, occurredAt: start, reason: .pause
        ), metadata: noMetadata).value
        _ = try await store.selectPlaybackEpisode(EpisodeID(feedID: bigID, guid: "e0"))
        try await store.setQueue([g("g2")])
        try await store.unfollow(feedID: goneID)

        await store.flushPersistence()
        XCTAssertGreaterThan(try feedAliasCount(at: storeURL, feedID: seenID), 0)
        let removed = try await store.purgeUnfollowed()

        XCTAssertEqual(removed, 5)
        XCTAssertEqual(Set(store.allEpisodes.filter { $0.id.feedID == goneID }.map(\.id.guid)), ["g0", "g1", "g2", "g3"])
        XCTAssertNotNil(store.unfollowedPodcasts[goneID])
        XCTAssertNil(store.unfollowedPodcasts[seenID])
        XCTAssertTrue(store.allEpisodes.filter { $0.id.feedID == seenID }.isEmpty)
        XCTAssertEqual(try feedAliasCount(at: storeURL, feedID: seenID), 0)
        XCTAssertGreaterThan(try feedAliasCount(at: storeURL, feedID: goneID), 0)
        XCTAssertEqual(store.allEpisodes.filter { $0.id.feedID == bigID }.count, 12)
        XCTAssertEqual(store.session.queue, [g("g2")])
        XCTAssertEqual(store.downloads.keys.sorted { $0.guid < $1.guid }, [g("g0")])

        let revision = store.snapshotRevision
        await store.resetWork()
        let again = try await store.purgeUnfollowed()
        let work = await store.work()
        XCTAssertEqual(again, 0)
        XCTAssertEqual(work.savedModels, 0)
        XCTAssertEqual(work.snapshotRebuilds, 0)
        XCTAssertEqual(store.snapshotRevision, revision)
    }

    /// A FeedHouse proxy's finished artifacts land on the matching episode, by guid or else by enclosure.
    @MainActor
    func testProxyArtifactsAreAppliedOnceMatchedByGUIDOrEnclosureAndUnknownOnesSkipped() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast("show", guids: ["e0", "e1", "e2"]))
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let feed = "https://example.com/show.xml"
        let updates = [
            ProxyEpisodeArtifacts(
                feed: feed, guid: "e0", duration: 123.5,
                transcripts: [ProxyTranscript(url: "https://p.example/t.vtt?v=aaaaaaaaaaaa", type: "text/vtt"),
                              ProxyTranscript(url: "https://p.example/t.json?v=aaaaaaaaaaaa", type: "application/json")],
                chapters: "https://p.example/c.json?v=bbbbbbbbbbbb", segments: "https://p.example/s.json?v=cccccccccccc"
            ),
            // The guid differs from the stored one; the enclosure still names the episode.
            ProxyEpisodeArtifacts(
                feed: feed, guid: "renamed", enclosure: "https://example.com/show/e1.mp3",
                chapters: "https://p.example/c1.json?v=dddddddddddd"
            ),
            ProxyEpisodeArtifacts(feed: feed, guid: "missing", chapters: "https://p.example/x.json"),
            ProxyEpisodeArtifacts(feed: "https://unknown.example/f.xml", guid: "e0", chapters: "https://p.example/y.json")
        ]
        await store.resetWork()
        let changed = try await store.applyProxyArtifacts(updates)
        XCTAssertEqual(changed, 2)

        let first = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e0")))
        XCTAssertEqual(first.duration, 123.5)
        XCTAssertEqual(first.chaptersURL?.absoluteString, "https://p.example/c.json?v=bbbbbbbbbbbb")
        XCTAssertEqual(first.segmentsURL?.absoluteString, "https://p.example/s.json?v=cccccccccccc")
        XCTAssertEqual(first.transcripts.map(\.mimeType), ["application/json", "text/vtt"], "JSON first")
        let second = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e1")))
        XCTAssertEqual(second.chaptersURL?.absoluteString, "https://p.example/c1.json?v=dddddddddddd")
        XCTAssertTrue(second.transcripts.isEmpty, "No transcripts in the update leaves the episode's own alone")
        let untouched = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e2")))
        XCTAssertNil(untouched.chaptersURL)

        let revision = store.snapshotRevision
        await store.resetWork()
        let again = try await store.applyProxyArtifacts(updates)
        let work = await store.work()
        XCTAssertEqual(again, 0)
        XCTAssertEqual(work.savedModels, 0)
        XCTAssertEqual(work.snapshotRebuilds, 0)
        XCTAssertEqual(store.snapshotRevision, revision)

        // A regenerated artifact has a new URL, which replaces the old one.
        let regenerated = try await store.applyProxyArtifacts([
            ProxyEpisodeArtifacts(feed: feed, guid: "e0", chapters: "https://p.example/c.json?v=eeeeeeeeeeee")
        ])
        XCTAssertEqual(regenerated, 1)
        XCTAssertEqual(
            store.episode(id: EpisodeID(feedID: feedID, guid: "e0"))?.chaptersURL?.absoluteString,
            "https://p.example/c.json?v=eeeeeeeeeeee"
        )
    }

    /// The length a proxy timed an episode's artifacts on is stored once, replaced when the timeline changes, and an
    /// older server's missing field means the ad-free timeline; a refresh never replaces what the updates announced.
    @MainActor
    func testProxyFileTimelineSizeIsStoredOnceReplacedAndKeptAcrossARefresh() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let plain = podcast("timed", guids: ["e0", "e1", "e2"])
        let outcome = try await store.follow(plain)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let feed = plain.effectiveURL.absoluteString
        func size(_ guid: String) -> Int64? {
            store.episode(id: EpisodeID(feedID: feedID, guid: guid))?.fileTimelineSize
        }
        let updates = [
            ProxyEpisodeArtifacts(feed: feed, guid: "e0", chapters: "https://p.example/c0.json?v=aaaaaaaaaaaa",
                                  timeline: "file", size: 48_123_456),
            ProxyEpisodeArtifacts(feed: feed, guid: "e1", chapters: "https://p.example/c1.json?v=bbbbbbbbbbbb",
                                  timeline: "ad_free"),
            ProxyEpisodeArtifacts(feed: feed, guid: "e2", chapters: "https://p.example/c2.json?v=cccccccccccc")
        ]
        await store.resetWork()
        let applied = try await store.applyProxyArtifacts(updates)
        XCTAssertEqual(applied, 3)
        XCTAssertEqual(size("e0"), 48_123_456)
        XCTAssertNil(size("e1"))
        XCTAssertNil(size("e2"), "A missing field is the ad-free timeline")

        let revision = store.snapshotRevision
        await store.resetWork()
        let repeated = try await store.applyProxyArtifacts(updates)
        let work = await store.work()
        XCTAssertEqual(repeated, 0)
        XCTAssertEqual(work.savedModels, 0)
        XCTAssertEqual(store.snapshotRevision, revision)

        // A refresh whose feed carries other URLs fills only what the updates left empty on a file-timed episode.
        let refreshed = Podcast(
            requestedURL: plain.requestedURL, effectiveURL: plain.effectiveURL, title: plain.title,
            episodes: plain.episodes.map { episode in
                Episode(guid: episode.guid, title: episode.title, description: episode.description,
                        enclosureURL: episode.enclosureURL, publicationDate: episode.publicationDate,
                        duration: episode.duration,
                        segmentsURL: URL(string: "https://feed.example/segments/\(episode.guid).json"),
                        chaptersURL: URL(string: "https://feed.example/chapters/\(episode.guid).json"))
            }
        )
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(refreshed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        let timed = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e0")))
        XCTAssertEqual(timed.chaptersURL?.absoluteString, "https://p.example/c0.json?v=aaaaaaaaaaaa")
        XCTAssertEqual(timed.segmentsURL?.absoluteString, "https://feed.example/segments/e0.json", "Nothing was announced")
        let adFree = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e1")))
        XCTAssertEqual(adFree.chaptersURL?.absoluteString, "https://feed.example/chapters/e1.json")

        // The proxy later says the file changed.
        let replaced = try await store.applyProxyArtifacts([
            ProxyEpisodeArtifacts(feed: feed, guid: "e0", timeline: "file", size: 51_000_000),
            ProxyEpisodeArtifacts(feed: feed, guid: "e1", timeline: "file", size: 7)
        ])
        XCTAssertEqual(replaced, 2)
        XCTAssertEqual(size("e0"), 51_000_000)
        XCTAssertEqual(size("e1"), 7)
    }

    // MARK: Connecting to a FeedHouse sync proxy

    private func proxied(_ original: String, host: String = "proxy.example.com", token: String = "token_1") -> URL {
        let encoded = Data(original.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return URL(string: "https://\(host)/u/\(token)/feed/\(encoded).xml")!
    }

    /// The old account's token must not reach another server, in any upload.
    @MainActor
    func testConnectingToAnotherServerSendsNothingOfTheOldProxy() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feedID = try await listenedShow(store)
        let original = URL(string: "https://example.com/show.xml")!
        let guid = store.podcasts.first?.podcastGUID
        try await baseline(store, generation: UUID(), subscriptions: [proxied(original.absoluteString)], actions: [])
        // A show only the old proxy has, listened to as well.
        let channel = proxied("https://tube.example/c/1")
        let audio = URL(string: "https://proxy.example.com/u/token_1/audio/aHR0cHM6Ly95LmV4YW1wbGUvdg.m4a")!
        let tube = try await store.follow(Podcast(
            requestedURL: channel, effectiveURL: channel, title: "Tube", provider: "tube",
            episodes: [Episode(guid: "v1", title: "V", enclosureURL: audio, publicationDate: start, duration: 600)]
        ), at: start)
        let tubeID = EpisodeID(feedID: try XCTUnwrap(tube.newFeedID), guid: "v1")
        try await store.setPlayed(tubeID, isPlayed: true)

        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [], actions: [])
        try await store.recordDownload(episodeID: tubeID, relativePath: "d/v1", byteCount: 1)
        try await store.setPlayed(tubeID, isPlayed: false)

        XCTAssertEqual(store.podcast(feedID: feedID)?.effectiveURL, original)
        XCTAssertEqual(store.podcast(feedID: feedID)?.podcastGUID, guid)
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e1"))).isPlayed)
        for (domain, expected) in [(GPodderSyncDomain.subscriptions, "example.com/show.xml"),
                                   (.playback, "example.com/show/e1.mp3")] {
            let captured = try await store.captureSyncBatch(domain: domain, limit: 100, expectedGeneration: generation)
            let body = String(decoding: try XCTUnwrap(captured).body, as: UTF8.self)
                .replacingOccurrences(of: "\\/", with: "/")
            XCTAssertTrue(body.contains(expected), body)
            for secret in ["proxy.example.com", "token_1", "tube.example", "/u/"] {
                XCTAssertFalse(body.contains(secret), "\(domain) carries \(secret)")
            }
        }
    }

    /// Minutes are shown as integers, so a length no integer holds crashed every screen that listed the episode.
    @MainActor
    func testAnImpossibleDurationIsUnknown() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let url = URL(string: "https://example.com/odd.xml")!
        let followed = try await store.follow(Podcast(
            requestedURL: url, effectiveURL: url, title: "Odd",
            episodes: [Episode(guid: "e0", title: "E", enclosureURL: URL(string: "https://example.com/odd/e0.mp3")!,
                               publicationDate: start, duration: 1e300)]
        ), at: start)
        let id = EpisodeID(feedID: try XCTUnwrap(followed.newFeedID), guid: "e0")
        XCTAssertNil(store.episode(id: id)?.duration)
        let changed = try await store.applyProxyArtifacts([
            ProxyEpisodeArtifacts(feed: url.absoluteString, guid: "e0", duration: 1e300)
        ])
        XCTAssertEqual(changed, 0)
        XCTAssertNil(store.episode(id: id)?.duration)
    }

    @MainActor
    private func baseline(
        _ store: LibraryStore, generation: UUID, subscriptions: [URL], actions: [GPodderEpisodeAction]
    ) async throws {
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://proxy.example.com")!, username: "listener", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: subscriptions.map(\.absoluteString), remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: actions, serverTimestamp: 1, responseServerTime: start),
            activeEpisodeID: nil, at: start
        )
    }

    /// A followed `show` with e1 played and e2 paused at 30 s, as a library connecting to the proxy holds it.
    @MainActor
    private func listenedShow(_ store: LibraryStore) async throws -> FeedID {
        let followed = try await store.follow(podcast("show", guids: ["e0", "e1", "e2"]), at: start)
        let feedID = try XCTUnwrap(followed.newFeedID)
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e1"), isPlayed: true)
        let started = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e2"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(started).token, position: 30, mediaDuration: 600, occurredAt: start, reason: .pause
        ), metadata: noMetadata).value
        return feedID
    }

    private func serverAction(_ podcast: URL, _ guid: String, position: Int) -> GPodderEpisodeAction {
        GPodderEpisodeAction(
            podcast: podcast.absoluteString, episode: "https://example.com/show/\(guid).mp3", guid: guid,
            action: "play", timestamp: Int(start.timeIntervalSince1970) + 5, position: position, started: 0, total: 600
        )
    }

    @MainActor
    func testBaselineMergesAProxiedServerListingWithTheOriginalsAndUploadsNothingTheServerHolds() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feedID = try await listenedShow(store)
        let original = URL(string: "https://example.com/show.xml")!
        let address = proxied(original.absoluteString)
        let guid = try XCTUnwrap(store.podcasts.first?.podcastGUID)
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [address], actions: [
            serverAction(address, "e1", position: 600), serverAction(address, "e2", position: 30)
        ])

        XCTAssertEqual(store.podcasts.count, 1)
        let merged = try XCTUnwrap(store.podcasts.first)
        XCTAssertEqual(merged.feedID, feedID)
        XCTAssertEqual(merged.effectiveURL, address)
        XCTAssertEqual(merged.requestedURL, original)
        XCTAssertEqual(merged.podcastGUID, guid)
        XCTAssertEqual(store.allEpisodes.filter { $0.id.feedID == feedID }.count, 3)
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e1"))).isPlayed)
        let upload = try await store.captureSyncBatch(domain: .playback, limit: 100, expectedGeneration: generation)
        XCTAssertNil(upload)
        let subscriptions = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(subscriptions)
    }

    @MainActor
    func testBaselineWithOriginalURLsStillUploadsNothingTheServerHolds() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        _ = try await listenedShow(store)
        let original = URL(string: "https://example.com/show.xml")!
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [original], actions: [
            serverAction(original, "e1", position: 600), serverAction(original, "e2", position: 30)
        ])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, original)
        let upload = try await store.captureSyncBatch(domain: .playback, limit: 100, expectedGeneration: generation)
        XCTAssertNil(upload)
    }

    /// What the listener has and the server lacks is uploaded under the podcast's address after the switch.
    @MainActor
    func testListeningTheServerLacksUploadsUnderTheProxiedAddress() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        _ = try await listenedShow(store)
        let address = proxied("https://example.com/show.xml")
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [address], actions: [
            serverAction(address, "e1", position: 600)
        ])
        let batch = try await store.captureSyncBatch(domain: .playback, limit: 100, expectedGeneration: generation)
        let actions = try JSONDecoder().decode([GPodderEpisodeAction].self, from: try XCTUnwrap(batch).body)
        XCTAssertEqual(actions.count, 1)
        let action = try XCTUnwrap(actions.first)
        XCTAssertEqual(action.podcast, address.absoluteString)
        XCTAssertEqual(action.episode, "https://example.com/show/e2.mp3")
        XCTAssertEqual(action.guid, "e2")
        XCTAssertEqual(action.position, 30)
        XCTAssertEqual(action.started, 0)
        XCTAssertEqual(action.total, 600)
    }

    @MainActor
    func testIncrementalProxiedAdditionSwitchesTheOriginalAndRemovalRemovesIt() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feedID = try await listenedShow(store)
        let original = URL(string: "https://example.com/show.xml")!
        let address = proxied(original.absoluteString)
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [original], actions: [
            serverAction(original, "e1", position: 600), serverAction(original, "e2", position: 30)
        ])
        let added = try await store.commitRemoteSubscriptions(
            additions: [address], removals: [], cursor: 2, pulledAt: start, expectedGeneration: generation
        )
        XCTAssertEqual(added, [feedID])
        XCTAssertEqual(store.podcasts.count, 1)
        XCTAssertEqual(store.podcasts.first?.effectiveURL, address)
        XCTAssertEqual(store.allEpisodes.filter { $0.id.feedID == feedID }.count, 3)

        _ = try await store.commitRemoteSubscriptions(
            additions: [], removals: [address], cursor: 3, pulledAt: start, expectedGeneration: generation
        )
        XCTAssertTrue(store.podcasts.isEmpty)
        XCTAssertNotNil(store.unfollowedPodcasts[feedID])
    }

    @MainActor
    func testRemoteActionsNamingTheProxiedAddressReachTheOriginalsEpisodes() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let followed = try await store.follow(podcast("show", guids: ["e0", "e1", "e2"]), at: start)
        let feedID = try XCTUnwrap(followed.newFeedID)
        let address = proxied("https://example.com/show.xml")
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [address], actions: [])
        // Neither the podcast address nor the guid is known to the library: only the episode URL matches.
        let stray = GPodderEpisodeAction(
            podcast: "https://proxy.example.com/u/other/feed/bm90LWtub3du.xml",
            episode: "https://example.com/show/e1.mp3", guid: nil, action: "play",
            timestamp: Int(start.timeIntervalSince1970) + 5, position: 120, started: 0, total: 600
        )
        try await store.commitRemoteEpisodeActions(
            [serverAction(address, "e0", position: 90), stray], cursor: 2, responseServerTime: start, pulledAt: start,
            isFullPull: false, activeEpisodeID: nil, expectedGeneration: generation
        )
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: feedID, guid: "e0"))?.progress, 90)
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: feedID, guid: "e1"))?.progress, 120)
    }

    // MARK: Shows only the proxy has

    private func sourced(_ address: URL, guid: String? = nil) -> Podcast {
        Podcast(
            requestedURL: address, effectiveURL: address, title: "Channel", declaredGUID: guid, provider: "videos",
            episodes: [Episode(guid: "v1", title: "V",
                               enclosureURL: URL(string: "https://videos.example.com/v1.m4a")!,
                               publicationDate: start, duration: 600)]
        )
    }

    /// A played `sourced` show left at its web page: followed through a proxy the connected server doesn't list.
    @MainActor
    private func strandedShow(
        _ store: LibraryStore, page: String, generation: UUID, guid: String? = nil
    ) async throws -> FeedID {
        let followed = try await store.follow(sourced(proxied(page), guid: guid), at: start)
        let feedID = try XCTUnwrap(followed.newFeedID)
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "v1"), isPlayed: true)
        try await baseline(store, generation: generation, subscriptions: [], actions: [])
        XCTAssertEqual(store.podcast(feedID: feedID)?.effectiveURL, URL(string: page))
        return feedID
    }

    /// Uploads the queued subscription, then pulls the server's full list: the show stays, once, with its listening.
    @MainActor
    private func assertUploadedAndKept(
        _ store: LibraryStore, _ feedID: FeedID, at address: URL, generation: UUID
    ) async throws {
        let captured = try await store.captureSyncBatch(
            domain: .subscriptions, limit: 100, expectedGeneration: generation
        )
        let body = String(decoding: try XCTUnwrap(captured).body, as: UTF8.self)
            .replacingOccurrences(of: "\\/", with: "/")
        XCTAssertTrue(body.contains(address.absoluteString), body)
        _ = try await store.commitRemoteSubscriptions(
            additions: [address], removals: [], cursor: 2, pulledAt: start, isFullPull: true,
            expectedGeneration: generation
        )
        XCTAssertEqual(store.podcasts.map(\.feedID), [feedID])
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "v1"))).isPlayed)
    }

    @MainActor
    func testFollowingAStrandedSourceShowAgainMovesItAndUploadsIt() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let page = "https://videos.example.com/channel/1"
        let generation = UUID()
        let feedID = try await strandedShow(store, page: page, generation: generation)
        let address = proxied(page, token: "token_2")
        _ = try await store.follow(sourced(address), at: start)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(sourced(address), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        XCTAssertEqual(store.podcast(feedID: feedID)?.effectiveURL, address)
        try await assertUploadedAndKept(store, feedID, at: address, generation: generation)
    }

    /// Another page address of the same show: only the guid its feed declares tells, at the next refresh.
    @MainActor
    func testAMergeThatDropsAPendingUploadQueuesOneForTheSurvivor() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let guid = "9b024349-ccf0-5f69-a609-6b82873eab3c"
        let generation = UUID()
        let feedID = try await strandedShow(
            store, page: "https://videos.example.com/channel/1", generation: generation, guid: guid
        )
        let address = proxied("https://videos.example.com/c/name", token: "token_2")
        let followed = try await store.follow(sourced(address, guid: guid), at: start)
        _ = try await store.commitFeedRefresh(
            feedID: try XCTUnwrap(followed.newFeedID),
            outcome: .modified(sourced(address, guid: guid), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        XCTAssertEqual(store.podcasts.map(\.feedID), [feedID])
        try await assertUploadedAndKept(store, feedID, at: address, generation: generation)
    }

    @MainActor
    func testAShowAtItsWebPageQueuesNoSubscriptionChange() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let generation = UUID()
        let feedID = try await strandedShow(
            store, page: "https://videos.example.com/channel/1", generation: generation
        )
        try await store.unfollow(feedID: feedID)
        let uploads = try await store.captureSyncBatch(
            domain: .subscriptions, limit: 100, expectedGeneration: generation
        )
        XCTAssertNil(uploads)
    }

    @MainActor
    func testAPublishersFeedCannotMarkItselfAsASourceShow() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let feed = sourced(URL(string: "https://example.com/own.xml")!)
        let previewed = try await store.storePreview(feed)
        XCTAssertNil(store.storedPodcast(feedID: previewed)?.provider)
        _ = try await store.follow(feed, at: start)
        _ = try await store.commitFeedRefresh(
            feedID: previewed, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
        XCTAssertNil(store.podcast(feedID: previewed)?.provider)
        let candidates = try await store.feedRefreshCandidates(now: start, force: true)
        XCTAssertEqual(candidates.map(\.feedID), [previewed])
    }

    // MARK: Stubs created for proxied addresses before the migration

    private func show(_ requested: URL, _ effective: URL, title: String) -> Podcast {
        Podcast(
            requestedURL: requested, effectiveURL: effective, title: title,
            episodes: ["e0", "e1", "e2"].map { guid in
                Episode(guid: guid, title: "Episode \(guid)", description: "Notes for \(guid)",
                        enclosureURL: URL(string: "https://example.com/\(title)/\(guid).mp3")!,
                        publicationDate: start, duration: 600)
            }
        )
    }

    /// The DOU state: the original podcast with history, and a stub per proxied address the server lists.
    @MainActor
    private func douLibrary(
        stubs: [URL]
    ) async throws -> (store: LibraryStore, original: FeedID, stubs: [FeedID], generation: UUID) {
        let store = try await LibraryStore.open(inMemory: true)
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: [], actions: [])
        let original = URL(string: "http://podcast.dou.ua/rss")!
        let effective = URL(string: "https://rss.libsyn.com/shows/307949/destinations/2467640.xml")!
        let followed = try await store.follow(show(original, effective, title: "dou"), at: start)
        let originalID = try XCTUnwrap(followed.newFeedID)
        try await store.setPlayed(EpisodeID(feedID: originalID, guid: "e1"), isPlayed: true)
        var stubIDs: [FeedID] = []
        for address in stubs {
            let stub = try await store.follow(show(address, address, title: "stub\(stubIDs.count)"), at: start)
            stubIDs.append(try XCTUnwrap(stub.newFeedID))
        }
        XCTAssertEqual(store.podcasts.count, 1 + stubs.count)
        return (store, originalID, stubIDs, generation)
    }

    @MainActor
    func testASyncMergesAnUntouchedProxyStubIntoTheOriginalPodcast() async throws {
        let address = proxied("http://podcast.dou.ua/rss")
        let (store, originalID, _, generation) = try await douLibrary(stubs: [address])
        _ = try await store.commitRemoteSubscriptions(
            additions: [address], removals: [], cursor: 2, pulledAt: start, expectedGeneration: generation
        )

        XCTAssertEqual(store.podcasts.count, 1)
        let merged = try XCTUnwrap(store.podcasts.first)
        XCTAssertEqual(merged.feedID, originalID)
        XCTAssertEqual(merged.effectiveURL, address)
        XCTAssertEqual(merged.requestedURL, URL(string: "http://podcast.dou.ua/rss")!)
        XCTAssertEqual(store.allEpisodes.count, 3)
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: originalID, guid: "e1"))).isPlayed)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)

        let revision = store.snapshotRevision
        _ = try await store.commitRemoteSubscriptions(
            additions: [address], removals: [], cursor: 3, pulledAt: start, expectedGeneration: generation
        )
        XCTAssertEqual(store.podcasts.count, 1)
        XCTAssertEqual(store.snapshotRevision, revision)
    }

    @MainActor
    func testAProxyStubWithListeningIsNotMerged() async throws {
        let address = proxied("http://podcast.dou.ua/rss")
        let (store, originalID, stubIDs, generation) = try await douLibrary(stubs: [address])
        try await store.setPlayed(EpisodeID(feedID: stubIDs[0], guid: "e0"), isPlayed: true)
        _ = try await store.commitRemoteSubscriptions(
            additions: [address], removals: [], cursor: 2, pulledAt: start, expectedGeneration: generation
        )

        XCTAssertEqual(Set(store.podcasts.map(\.feedID)), [originalID, stubIDs[0]])
        XCTAssertEqual(store.allEpisodes.count, 6)
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: stubIDs[0], guid: "e0"))).isPlayed)
    }

    @MainActor
    func testStubsForTheRequestedAndTheEffectiveAddressBothMergeIntoTheOriginal() async throws {
        let first = proxied("http://podcast.dou.ua/rss")
        let second = proxied("https://rss.libsyn.com/shows/307949/destinations/2467640.xml")
        let (store, originalID, _, generation) = try await douLibrary(stubs: [first, second])
        _ = try await store.commitRemoteSubscriptions(
            additions: [first, second], removals: [], cursor: 2, pulledAt: start, expectedGeneration: generation
        )

        XCTAssertEqual(store.podcasts.count, 1)
        let merged = try XCTUnwrap(store.podcasts.first)
        XCTAssertEqual(merged.feedID, originalID)
        XCTAssertEqual(merged.effectiveURL, first)
        XCTAssertEqual(store.allEpisodes.count, 3)
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: originalID, guid: "e1"))).isPlayed)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)
    }

    /// Connects an empty library to a proxy listing `addresses`: a subscribed stub per address, in library order.
    @MainActor
    private func connectedStubs(_ addresses: [URL]) async throws -> (LibraryStore, [(id: FeedID, url: URL)], UUID) {
        let store = try await LibraryStore.open(inMemory: true)
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: addresses, actions: [])
        XCTAssertEqual(Set(store.podcasts.map(\.requestedURL)), Set(addresses))
        return (store, store.podcasts.map { ($0.feedID, $0.requestedURL) }, generation)
    }

    @MainActor
    private func refresh(
        _ store: LibraryStore, _ feedID: FeedID, requested: URL, effective: URL, guid: String? = nil
    ) async throws {
        let episodes = show(requested, effective, title: "show").episodes
        let feed = Podcast(requestedURL: requested, effectiveURL: effective, title: "show", declaredGUID: guid,
                           episodes: episodes)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed, FeedResponseMetadata()), at: start, alertsAuthorized: false
        )
    }

    @MainActor
    func testTwoProxiedAddressesOfOneShowMergeOnceTheirFeedsDeclareTheSameGUID() async throws {
        let (store, stubs, generation) = try await connectedStubs([
            proxied("https://a.example/feed.xml"), proxied("https://b.example/feed.xml")
        ])
        try await refresh(store, stubs[0].id, requested: stubs[0].url, effective: stubs[0].url, guid: "publisher-guid")
        XCTAssertEqual(store.podcasts.count, 2)
        try await refresh(store, stubs[1].id, requested: stubs[1].url, effective: stubs[1].url, guid: "publisher-guid")

        XCTAssertEqual(store.podcasts.map(\.feedID), [stubs[0].id])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, stubs[0].url)
        XCTAssertEqual(store.allEpisodes.count, 3)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)
    }

    /// One feed declares no guid, so its record holds the guid derived from its own address; the other feed
    /// declares that same value (a guid derived from the final URL after redirects).
    @MainActor
    func testAFeedDeclaringTheGUIDAnotherRecordDerivedMergesWithIt() async throws {
        let (store, stubs, generation) = try await connectedStubs([
            proxied("https://a.example/feed.xml"), proxied("https://b.example/feed.xml")
        ])
        try await refresh(store, stubs[0].id, requested: stubs[0].url, effective: stubs[0].url)
        let derived = try XCTUnwrap(store.podcasts.first { $0.feedID == stubs[0].id }?.podcastGUID)
        XCTAssertEqual(derived, PodcastGUID.derived(from: stubs[0].url))
        XCTAssertEqual(store.podcasts.count, 2)
        try await refresh(store, stubs[1].id, requested: stubs[1].url, effective: stubs[1].url, guid: derived)

        XCTAssertEqual(store.podcasts.map(\.feedID), [stubs[0].id])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, stubs[0].url)
        XCTAssertEqual(store.allEpisodes.count, 3)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)
    }

    @MainActor
    func testTwoProxiedAddressesWhoseFeedsResolveToEachOtherMerge() async throws {
        let (store, stubs, generation) = try await connectedStubs([
            proxied("http://podcast.dou.ua/rss"),
            proxied("https://rss.libsyn.com/shows/307949/destinations/2467640.xml")
        ])
        // The redirect behind the first address leads to the second: its effective address is the other's.
        try await refresh(store, stubs[0].id, requested: stubs[0].url, effective: stubs[1].url)

        XCTAssertEqual(store.podcasts.map(\.feedID), [stubs[0].id])
        XCTAssertEqual(store.podcasts.first?.requestedURL, stubs[0].url)
        XCTAssertEqual(store.podcasts.first?.effectiveURL, stubs[1].url)
        XCTAssertEqual(store.allEpisodes.count, 3)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)
    }

    /// A new token brings every podcast back under a new address, with no removals, while a refresh that read the old
    /// addresses is still running.
    @MainActor
    func testANewTokenForAWholeLibraryAddsNoPodcast() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let listened = try await listenedShow(store)
        let originals = ["https://example.com/show.xml"] + (1..<22).map {
            $0 % 2 == 0 ? "http://host\($0).example/feed/" : "https://host\($0).example/rss?id=\($0)"
        }
        let generation = UUID()
        try await baseline(store, generation: generation, subscriptions: originals.map { proxied($0) }, actions: [])
        XCTAssertEqual(store.podcasts.count, 22)
        for (index, podcast) in store.podcasts.enumerated() where podcast.feedID != listened {
            try await refresh(store, podcast.feedID, requested: podcast.effectiveURL, effective: podcast.effectiveURL,
                              guid: "guid-\(index)")
        }
        let old = store.podcasts

        _ = try await store.commitRemoteSubscriptions(
            additions: originals.map { proxied($0, token: "token_2") }, removals: [], cursor: 2, pulledAt: start,
            expectedGeneration: generation
        )
        XCTAssertEqual(store.podcasts.map(\.feedID), old.map(\.feedID))
        for (index, podcast) in old.enumerated() where podcast.feedID != listened {
            try await refresh(store, podcast.feedID, requested: podcast.effectiveURL, effective: podcast.effectiveURL,
                              guid: "guid-\(index)")
        }
        XCTAssertEqual(store.podcasts.map(\.feedID), old.map(\.feedID))
        XCTAssertEqual(Set(store.podcasts.map(\.effectiveURL)), Set(originals.map { proxied($0, token: "token_2") }))
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: listened, guid: "e2"))?.progress, 30)
    }

    /// Two addresses of one show were merged; the server now lists only the one the podcast isn't held under.
    @MainActor
    func testANewTokenForAMergedAddressFindsThePodcast() async throws {
        let (first, second) = ("https://a.example/feed.xml", "https://b.example/feed.xml")
        let (store, stubs, generation) = try await connectedStubs([proxied(first), proxied(second)])
        for stub in stubs {
            try await refresh(store, stub.id, requested: stub.url, effective: stub.url, guid: "publisher-guid")
        }
        let kept = try XCTUnwrap(store.podcasts.first)
        XCTAssertEqual(store.podcasts.count, 1)
        let episode = EpisodeID(feedID: kept.feedID, guid: "e1")
        try await store.setPlayed(episode, isPlayed: true)
        let other = kept.effectiveURL == proxied(first) ? second : first

        _ = try await store.commitRemoteSubscriptions(
            additions: [proxied(other, token: "token_2")], removals: [], cursor: 2, pulledAt: start,
            expectedGeneration: generation
        )
        XCTAssertEqual(store.podcasts.map(\.feedID), [kept.feedID])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, proxied(other, token: "token_2"))
        XCTAssertTrue(try XCTUnwrap(store.episode(id: episode)).isPlayed)
    }

    /// The server moved the show to its other address: the podcast with history comes back under the listed one.
    @MainActor
    func testAMergedPodcastTakesTheAddressTheServerLists() async throws {
        let (first, listed) = (proxied("https://a.example/feed.xml"), proxied("https://b.example/feed.xml"))
        let (store, stubs, generation) = try await connectedStubs([first])
        let kept = stubs[0].id
        try await refresh(store, kept, requested: first, effective: first, guid: "publisher-guid")
        try await store.setPlayed(EpisodeID(feedID: kept, guid: "e1"), isPlayed: true)
        func pull() async throws {
            _ = try await store.commitRemoteSubscriptions(
                additions: [listed], removals: [], cursor: 2, pulledAt: start, isFullPull: true,
                expectedGeneration: generation
            )
        }
        try await pull()
        let copy = try XCTUnwrap(store.podcasts.first).feedID
        XCTAssertNotEqual(copy, kept)
        try await refresh(store, copy, requested: listed, effective: listed, guid: "publisher-guid")
        XCTAssertEqual(store.podcasts.map(\.feedID), [kept])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, listed)
        try await pull()
        XCTAssertEqual(store.podcasts.map(\.feedID), [kept])
        XCTAssertTrue(try XCTUnwrap(store.episode(id: EpisodeID(feedID: kept, guid: "e1"))).isPlayed)
    }

    /// Removing an address a merge left behind says nothing about the one the podcast has now.
    @MainActor
    func testRemovingAFormerAddressDoesNotUnfollow() async throws {
        let (first, second) = (proxied("https://a.example/feed.xml"), proxied("https://b.example/feed.xml"))
        let (store, stubs, generation) = try await connectedStubs([first, second])
        for stub in stubs {
            try await refresh(store, stub.id, requested: stub.url, effective: stub.url, guid: "publisher-guid")
        }
        let podcast = try XCTUnwrap(store.podcasts.first)
        XCTAssertEqual(store.podcasts.count, 1)
        let former = podcast.effectiveURL == first ? second : first
        func remove(_ address: URL, cursor: Int) async throws -> Bool {
            _ = try await store.commitRemoteSubscriptions(
                additions: [], removals: [address], cursor: cursor, pulledAt: start, expectedGeneration: generation
            )
            return try await store.syncAccount()?.needsFullRepair == true
        }
        // The event under the cursor already reached: seen before.
        let again = try await remove(former, cursor: 1)
        XCTAssertFalse(again)
        XCTAssertEqual(store.podcasts.map(\.feedID), [podcast.feedID])
        let needsRepair = try await remove(former, cursor: 2)
        XCTAssertTrue(needsRepair)
        XCTAssertEqual(store.podcasts.map(\.feedID), [podcast.feedID])
        _ = try await remove(podcast.effectiveURL, cursor: 3)
        XCTAssertTrue(store.podcasts.isEmpty)
    }

    /// What build 75 left behind: the copy goes with its first refresh, the listened-to podcast stays.
    @MainActor
    func testACopyMadeByANewTokenMergesWithItsFirstRefresh() async throws {
        let (first, second) = (proxied("https://a.example/feed.xml"), proxied("https://b.example/feed.xml", token: "token_2"))
        let (store, stubs, generation) = try await connectedStubs([first, second])
        let kept = try XCTUnwrap(stubs.first { $0.url == first })
        let copy = try XCTUnwrap(stubs.first { $0.url == second })
        try await refresh(store, kept.id, requested: first, effective: first, guid: "publisher-guid")
        let episode = EpisodeID(feedID: kept.id, guid: "e1")
        try await store.setPlayed(episode, isPlayed: true)
        XCTAssertEqual(store.podcasts.count, 2)

        try await refresh(store, copy.id, requested: second, effective: second, guid: "publisher-guid")

        XCTAssertEqual(store.podcasts.map(\.feedID), [kept.id])
        XCTAssertEqual(store.podcasts.first?.effectiveURL, second, "The earlier token's address is dead")
        XCTAssertTrue(try XCTUnwrap(store.episode(id: episode)).isPlayed)
        let uploads = try await store.captureSyncBatch(domain: .subscriptions, limit: 100, expectedGeneration: generation)
        XCTAssertNil(uploads)
    }

    /// A follow that arrives by sync isn't dated: the date the record still holds is the earlier local unfollow.
    @MainActor
    func testAFollowArrivingBySyncHasNoFollowDate() async throws {
        let store = try await LibraryStore.open(inMemory: true, followDatesSince: .distantPast)
        let followed = try await store.follow(podcast("synced", guids: ["e1"]), at: start)
        let feedID = try XCTUnwrap(followed.newFeedID)
        XCTAssertEqual(store.podcasts.first { $0.feedID == feedID }?.followedAt, start)
        try await store.unfollow(feedID: feedID)
        let generation = UUID()
        _ = try await store.commitSyncBaseline(
            configuration: GPodderConfiguration(
                serverURL: URL(string: "https://sync.example.com")!, username: "listener", deviceID: "phone"
            ),
            generation: generation, credentialKey: "account.\(generation.uuidString).secret",
            serverKindRaw: "standard", actionCursorSupported: true,
            subscriptions: GPodderSubscriptionPullResult(add: [], remove: [], timestamp: 1),
            actions: GPodderEpisodeActionPullResult(actions: [], serverTimestamp: 1),
            activeEpisodeID: nil, at: start
        )
        _ = try await store.commitRemoteSubscriptions(
            additions: [URL(string: "https://example.com/synced.xml")!], removals: [], cursor: 2,
            pulledAt: start, expectedGeneration: generation
        )

        let refollowed = try XCTUnwrap(store.podcasts.first { $0.feedID == feedID })
        XCTAssertNil(refollowed.followedAt)
    }

    /// URL aliases of the feed record `feedID` names, read straight from the store file.
    private func feedAliasCount(at storeURL: URL, feedID: FeedID) throws -> Int {
        let schema = Schema(versionedSchema: SchemaV15.self)
        let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
        let context = ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        let target = feedID.rawValue
        return try context.fetchCount(FetchDescriptor<SchemaV6.StoredURLAliasRecord>(
            predicate: #Predicate { $0.kindRaw == "feed" && $0.targetID == target }
        ))
    }

    /// Importing pre-account sync state indexes the episodes once, however many actions it carries.
    @MainActor
    func testLegacyImportReadsEachEpisodeOnce() async throws {
        let (store, feedID) = try await library(episodes: 200)
        // Every enclosure moves, so an action naming an old one is found through its alias.
        let moved = podcast("moved", guids: (0..<200).map { "e\($0)" }).episodes
        _ = try await store.commitFeedRefresh(
            feedID: feedID,
            outcome: .modified(Podcast(requestedURL: URL(string: "https://example.com/big.xml")!,
                                       effectiveURL: URL(string: "https://example.com/big.xml")!,
                                       title: "big", episodes: moved), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        await store.resetWork()
        let suite = makeIsolatedDefaultsSuite()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set("https://sync.example.com", forKey: "gpodder.serverURL")
        defaults.set("user", forKey: "gpodder.username")
        defaults.set("phone", forKey: "gpodder.deviceID")
        let directory = try makeTemporaryDirectory()
        let actions = (0..<4).map { "e\($0)" }.map { guid in
            GPodderEpisodeAction(podcast: "https://example.com/big.xml", episode: "https://example.com/moved/\(guid).mp3",
                                 guid: guid, action: "play", timestamp: 10, position: 12, total: 600)
        } + ["e4", "unknown"].map { name in
            GPodderEpisodeAction(podcast: "https://example.com/big.xml", episode: "https://example.com/big/\(name).mp3",
                                 guid: nil, action: "play", timestamp: 10, position: 12, total: 600)
        }
        try JSONEncoder().encode(actions.map { ["action": $0] })
            .write(to: directory.appendingPathComponent("episode-actions.json"))

        try await store.importLegacySyncState(
            from: GPodderStateStore(defaultsSuiteName: suite, secrets: InMemorySecrets(), directory: directory)
        )
        let work = await store.work()
        // One scan of both feeds, then one row for each of the five matched actions' sync markers.
        XCTAssertEqual(work.episodeRowsFetched, 400 + 5)
        // Aliases are read by key, not all loaded for each action the episode index misses.
        XCTAssertLessThan(work.rowsFetched - work.episodeRowsFetched, 100)
    }

    /// Launch loads each episode once, and an up-to-date store skips the alias backfill.
    @MainActor
    func testOpeningLoadsEachEpisodeOnce() async throws {
        let storeURL = try makeTemporaryDirectory().appendingPathComponent("library.store")
        let store = try await LibraryStore.open(storeURL: storeURL)
        _ = try await store.follow(podcast("big", guids: (0..<200).map { "e\($0)" }))
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let work = await reopened.work()
        XCTAssertEqual(work.episodeRowsFetched, 200)
        // The 202 aliases aren't loaded: what remains is the podcast, playback and sync rows.
        XCTAssertLessThan(work.rowsFetched - work.episodeRowsFetched, 10)
    }
}
