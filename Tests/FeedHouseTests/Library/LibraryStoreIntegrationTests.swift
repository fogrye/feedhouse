import Foundation
import Observation
import Synchronization
import XCTest
@testable import FeedHouse
import FeedHouseCore
import SwiftData

final class LibraryStoreIntegrationTests: XCTestCase {
    private var directory: URL!
    private var storeURL: URL { directory.appendingPathComponent("library.store") }

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
    }

    @MainActor
    func testLocalSessionListeningAndDownloadSurviveRelaunchWithoutAccount() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let nextID = EpisodeID(feedID: feedID, guid: "two")
        let selected = try await store.selectPlaybackEpisode(episodeID)
        let selection = try XCTUnwrap(selected)
        let metadata = PlaybackSessionMetadata(queue: [nextID], rate: 1.5, sleepDeadline: nil,
                                               sleepEndEpisode: nil)
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 42.125, mediaDuration: 80,
            occurredAt: Date(), reason: .pause
        ), metadata: metadata).value
        try await store.recordDownload(episodeID: episodeID, relativePath: "downloads/one.mp3", byteCount: 12)
        let account = try await store.syncAccount()
        XCTAssertNil(account)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.session.current, episodeID)
        XCTAssertEqual(reopened.episode(id: episodeID)?.progress, 42.125)
        XCTAssertEqual(reopened.session.queue, [nextID])
        XCTAssertEqual(reopened.session.rate, 1.5)
        XCTAssertEqual(reopened.downloads[episodeID]?.byteCount, 12)
        let health = try await reopened.syncDomainStatuses()
        XCTAssertEqual(health.map(\.pendingCount), [0, 0])
    }

    @MainActor
    func testTranscriptLinksAndFeedLanguageSurviveRelaunch() async throws {
        let link = TranscriptLink(
            url: URL(string: "https://example.com/one.vtt")!, mimeType: "text/vtt", language: "en", rel: "captions"
        )
        let store = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await store.follow(Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Example",
            language: "en-us",
            episodes: [
                Episode(guid: "one", title: "One",
                        enclosureURL: URL(string: "https://example.com/one.mp3")!, transcripts: [link]),
                Episode(guid: "two", title: "Two", enclosureURL: URL(string: "https://example.com/two.mp3")!)
            ]
        ))
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        let one = try XCTUnwrap(reopened.episode(id: EpisodeID(feedID: feedID, guid: "one")))
        let two = try XCTUnwrap(reopened.episode(id: EpisodeID(feedID: feedID, guid: "two")))
        XCTAssertEqual(one.transcripts, [link])
        XCTAssertEqual(one.language, "en-us")
        XCTAssertEqual(two.transcripts, [])
    }

    /// Generated chapters live apart from the feed's: refreshes keep them, and the feed's own chapters win.
    @MainActor
    func testGeneratedChaptersSurviveRelaunchAndRefreshUntilTheFeedHasItsOwn() async throws {
        let feedURL = URL(string: "https://example.com/feed.xml")!
        func feed(chapters: [Chapter]) -> Podcast {
            Podcast(requestedURL: feedURL, effectiveURL: feedURL, title: "Example", episodes: [
                Episode(guid: "one", title: "One", enclosureURL: URL(string: "https://example.com/one.mp3")!,
                        chapters: chapters)
            ])
        }
        let generated = [Chapter(title: "Opening", startTime: 0), Chapter(title: "Interview", startTime: 600)]
        let declared = [Chapter(title: "Intro", startTime: 0), Chapter(title: "News", startTime: 90)]
        let store = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await store.follow(feed(chapters: []))
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "one")
        XCTAssertEqual(store.episode(id: id)?.chaptersWereGenerated, false)

        try await store.setGeneratedChapters(generated, origin: .cloud(model: "gpt-test"), for: id)
        XCTAssertEqual(store.episode(id: id)?.chapters, generated)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed(chapters: []), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: id)?.chapters, generated)
        XCTAssertEqual(reopened.episode(id: id)?.chaptersWereGenerated, true)
        XCTAssertEqual(reopened.episode(id: id)?.generatedChaptersOrigin, .cloud(model: "gpt-test"))
        XCTAssertEqual(reopened.episode(id: id)?.hasFeedChapters, false)

        _ = try await reopened.commitFeedRefresh(
            feedID: feedID, outcome: .modified(feed(chapters: declared), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertEqual(reopened.episode(id: id)?.chapters, declared)
        XCTAssertEqual(reopened.episode(id: id)?.hasFeedChapters, true)
    }

    @MainActor
    func testMetadataAfterExplicitPlayedAndStaleCheckpointCannotRewind() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let id = EpisodeID(feedID: feedID, guid: "one")
        let selected = try await store.selectPlaybackEpisode(id)
        let selection = try XCTUnwrap(selected)
        try await store.setPlayed(id, isPlayed: true)
        let metadata = PlaybackSessionMetadata(queue: [], rate: 2, sleepDeadline: nil,
                                               sleepEndEpisode: nil)
        try await store.enqueuePlaybackMetadata(metadata).value
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 11, mediaDuration: 80,
            occurredAt: Date(), reason: .periodic
        ), metadata: metadata).value
        XCTAssertTrue(try XCTUnwrap(store.episode(id: id)).isPlayed)
        try await store.setPlayed(id, isPlayed: false)
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 70, mediaDuration: 80,
            occurredAt: Date(), reason: .pause
        ), metadata: metadata).value
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: id)?.progress, 0)
        XCTAssertFalse(try XCTUnwrap(reopened.episode(id: id)).isPlayed)
        XCTAssertEqual(reopened.session.rate, 2)
    }

    @MainActor
    func testDeclaredV1ThroughV5SchemasMigrateAndReopenWithoutReset() async throws {
        for version in 1...5 {
            let path = directory.appendingPathComponent("v\(version).store")
            try seedLegacyStore(version: version, url: path)
            let library = try await LibraryStore.open(storeURL: path)
            let episode = try XCTUnwrap(library.allEpisodes.first)
            XCTAssertEqual(episode.progress, 19)
            XCTAssertEqual(episode.listening.position, 19)
            XCTAssertGreaterThan(episode.listening.furthestPosition, 0)
            XCTAssertEqual(library.session.current?.guid, "legacy")
            if version >= 3 {
                XCTAssertEqual(library.session.queue.first?.guid, "legacy")
                XCTAssertEqual(library.downloads.first?.value.byteCount, 5)
            }
            if version >= 2 {
                let configured = try await library.syncAccount()
                let account = try XCTUnwrap(configured)
                XCTAssertEqual(account.actionCursor, 42)
                XCTAssertTrue(account.needsFullRepair)
                let health = try await library.syncDomainStatuses()
                XCTAssertEqual(health.first(where: { $0.domain == .subscriptions })?.pendingCount, 1)
            }
            let reopened = try await LibraryStore.open(storeURL: path)
            XCTAssertEqual(reopened.episode(id: episode.id)?.listening.passID, episode.listening.passID)
            XCTAssertEqual(reopened.episode(id: episode.id)?.progress, 19)
        }
    }

    @MainActor
    func testV6PlaybackStoreMigratesWithoutLosingPodcastOrSession() async throws {
        let schema = Schema(versionedSchema: SchemaV6.self)
        let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(SchemaV6.StoredPodcastRecord(
            feedID: "v6-feed", requestedURL: "https://example.com/v6.xml",
            effectiveURL: "https://example.com/v6.xml", title: "Retained Podcast",
            author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
        ))
        let playback = SchemaV6.StoredPlaybackRecord()
        playback.rate = 1.25
        context.insert(playback)
        try context.save()

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(migrated.snapshot.podcasts.map(\.title), ["Retained Podcast"])
        XCTAssertEqual(migrated.snapshot.rate, 1.25)
        XCTAssertNil(migrated.snapshot.pausedAt)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.podcasts.map(\.title), ["Retained Podcast"])
        XCTAssertEqual(reopened.session.rate, 1.25)
    }

    @MainActor
    func testV10StoreOpensUnderV11KeepingPodcastsEpisodesQueueAndSession() async throws {
        do {
            let schema = Schema(versionedSchema: SchemaV10.self)
            let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            context.insert(SchemaV8.StoredPodcastRecord(
                feedID: "v10-feed", requestedURL: "https://example.com/v10.xml",
                effectiveURL: "https://example.com/v10.xml", title: "Retained Podcast",
                author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            ))
            let episode = SchemaV10.StoredEpisodeRecord()
            episode.stableID = "8:v10-feede1"
            episode.feedID = "v10-feed"
            episode.guid = "e1"
            episode.title = "Retained episode"
            episode.enclosureURL = "https://example.com/v10/e1.mp3"
            episode.progress = 12
            episode.queuePosition = 0
            context.insert(episode)
            let playback = SchemaV7.StoredPlaybackRecord()
            playback.currentEpisodeKey = episode.stableID
            playback.position = 12
            playback.rate = 1.5
            context.insert(playback)
            try context.save()
        }

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(migrated.podcasts.map(\.title), ["Retained Podcast"])
        let stored = try XCTUnwrap(migrated.allEpisodes.first)
        XCTAssertEqual(stored.title, "Retained episode")
        XCTAssertEqual(stored.progress, 12)
        XCTAssertNil(stored.episodeType)
        XCTAssertEqual(migrated.session.queue, [stored.id])
        XCTAssertEqual(migrated.session.current, stored.id)
        XCTAssertEqual(migrated.session.rate, 1.5)
        // A refresh after migration writes the new column, and it survives a reopen.
        let url = URL(string: "https://example.com/v10.xml")!
        _ = try await migrated.commitFeedRefresh(
            feedID: stored.id.feedID,
            outcome: .modified(Podcast(
                requestedURL: url, effectiveURL: url, title: "Retained Podcast",
                episodes: [Episode(guid: "e1", title: "Retained episode",
                                   enclosureURL: URL(string: "https://example.com/v10/e1.mp3")!,
                                   episodeType: .bonus)]
            ), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertEqual(migrated.episode(id: stored.id)?.episodeType, .bonus)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: stored.id)?.episodeType, .bonus)
        XCTAssertEqual(reopened.session.queue, [stored.id])
    }

    @MainActor
    func testV11StoreOpensUnderV12KeepingEpisodesAndTakingSegmentsURLs() async throws {
        do {
            let schema = Schema(versionedSchema: SchemaV11.self)
            let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            context.insert(SchemaV8.StoredPodcastRecord(
                feedID: "v11-feed", requestedURL: "https://example.com/v11.xml",
                effectiveURL: "https://example.com/v11.xml", title: "Retained Podcast",
                author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            ))
            let episode = SchemaV11.StoredEpisodeRecord()
            episode.stableID = "8:v11-feede1"
            episode.feedID = "v11-feed"
            episode.guid = "e1"
            episode.title = "Retained episode"
            episode.enclosureURL = "https://example.com/v11/e1.mp3"
            episode.progress = 5
            context.insert(episode)
            try context.save()
        }

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        let stored = try XCTUnwrap(migrated.allEpisodes.first)
        XCTAssertEqual(stored.title, "Retained episode")
        XCTAssertEqual(stored.progress, 5)
        XCTAssertNil(stored.segmentsURL)
        let url = URL(string: "https://example.com/v11.xml")!
        let segments = URL(string: "https://example.com/v11/e1.json")!
        _ = try await migrated.commitFeedRefresh(
            feedID: stored.id.feedID,
            outcome: .modified(Podcast(
                requestedURL: url, effectiveURL: url, title: "Retained Podcast",
                episodes: [Episode(guid: "e1", title: "Retained episode",
                                   enclosureURL: URL(string: "https://example.com/v11/e1.mp3")!,
                                   segmentsURL: segments)]
            ), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: stored.id)?.segmentsURL, segments)
    }

    @MainActor
    func testV12StoreOpensUnderV13KeepingEpisodesAndTakingChaptersURLs() async throws {
        do {
            let schema = Schema(versionedSchema: SchemaV12.self)
            let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            context.insert(SchemaV8.StoredPodcastRecord(
                feedID: "v12-feed", requestedURL: "https://example.com/v12.xml",
                effectiveURL: "https://example.com/v12.xml", title: "Retained Podcast",
                author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            ))
            let episode = SchemaV12.StoredEpisodeRecord()
            episode.stableID = "8:v12-feede1"
            episode.feedID = "v12-feed"
            episode.guid = "e1"
            episode.title = "Retained episode"
            episode.enclosureURL = "https://example.com/v12/e1.mp3"
            episode.progress = 7
            context.insert(episode)
            try context.save()
        }

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        let stored = try XCTUnwrap(migrated.allEpisodes.first)
        XCTAssertEqual(stored.title, "Retained episode")
        XCTAssertEqual(stored.progress, 7)
        XCTAssertNil(stored.chaptersURL)
        let url = URL(string: "https://example.com/v12.xml")!
        let chapters = URL(string: "https://example.com/v12/e1-chapters.json")!
        _ = try await migrated.commitFeedRefresh(
            feedID: stored.id.feedID,
            outcome: .modified(Podcast(
                requestedURL: url, effectiveURL: url, title: "Retained Podcast",
                episodes: [Episode(guid: "e1", title: "Retained episode",
                                   enclosureURL: URL(string: "https://example.com/v12/e1.mp3")!,
                                   chaptersURL: chapters)]
            ), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: stored.id)?.chaptersURL, chapters)
    }

    @MainActor
    func testV13StoreOpensUnderV14KeepingEpisodesAndTakingFileTimelineSizes() async throws {
        do {
            let schema = Schema(versionedSchema: SchemaV13.self)
            let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            context.insert(SchemaV8.StoredPodcastRecord(
                feedID: "v13-feed", requestedURL: "https://example.com/v13.xml",
                effectiveURL: "https://example.com/v13.xml", title: "Retained Podcast",
                author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            ))
            let episode = SchemaV13.StoredEpisodeRecord()
            episode.stableID = "8:v13-feede1"
            episode.feedID = "v13-feed"
            episode.guid = "e1"
            episode.title = "Retained episode"
            episode.enclosureURL = "https://example.com/v13/e1.mp3"
            episode.progress = 9
            context.insert(episode)
            try context.save()
        }

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        let stored = try XCTUnwrap(migrated.allEpisodes.first)
        XCTAssertEqual(stored.title, "Retained episode")
        XCTAssertEqual(stored.progress, 9)
        XCTAssertNil(stored.fileTimelineSize)
        _ = try await migrated.applyProxyArtifacts([
            ProxyEpisodeArtifacts(
                feed: "https://example.com/v13.xml", guid: "e1", timeline: "file", size: 48_123_456
            )
        ])
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: stored.id)?.fileTimelineSize, 48_123_456)
    }

    @MainActor
    func testV14StoreOpensUnderV15KeepingPodcastsAndTakingTheProvider() async throws {
        let url = URL(string: "https://example.com/v14.xml")!
        let original = Data("https://videos.example.com/channel/1".utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let proxied = URL(string: "https://proxy.example.com/u/token/feed/\(original).xml")!
        do {
            let schema = Schema(versionedSchema: SchemaV14.self)
            let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(container)
            let plain = SchemaV8.StoredPodcastRecord(
                feedID: "v14-feed", requestedURL: url.absoluteString, effectiveURL: url.absoluteString,
                title: "Retained Podcast", author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            )
            plain.etag = "plain"
            context.insert(plain)
            let channel = SchemaV8.StoredPodcastRecord(
                feedID: "v14-channel", requestedURL: proxied.absoluteString, effectiveURL: proxied.absoluteString,
                title: "Channel", author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 1
            )
            channel.etag = "stale"
            channel.lastModified = "Mon, 01 Jan 2024 00:00:00 GMT"
            context.insert(channel)
            let episode = SchemaV14.StoredEpisodeRecord()
            episode.stableID = "8:v14-feede1"
            episode.feedID = "v14-feed"
            episode.guid = "e1"
            episode.title = "Retained episode"
            episode.enclosureURL = "https://example.com/v14/e1.mp3"
            episode.progress = 9
            context.insert(episode)
            try context.save()
        }

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        let podcast = try XCTUnwrap(migrated.podcasts.first { $0.effectiveURL == url })
        XCTAssertEqual(podcast.title, "Retained Podcast")
        XCTAssertNil(podcast.provider)
        XCTAssertEqual(migrated.allEpisodes.first?.progress, 9)
        let upgraded = try await migrated.feedRefreshCandidates(now: Date())
        let validators = Dictionary(uniqueKeysWithValues: upgraded.map { ($0.url, $0.validators) })
        XCTAssertEqual(validators[url]?.etag, "plain")
        XCTAssertNil(validators[proxied]?.etag)
        XCTAssertNil(validators[proxied]?.lastModified)
        _ = try await migrated.commitFeedRefresh(
            feedID: FeedID(rawValue: "v14-channel"),
            outcome: .modified(Podcast(
                requestedURL: proxied, effectiveURL: proxied, title: "Channel", provider: "videos", episodes: []
            ), FeedResponseMetadata(etag: "new")),
            at: Date(), alertsAuthorized: false
        )
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.podcast(feedID: FeedID(rawValue: "v14-channel"))?.provider, "videos")
        // The validators are dropped on the upgrade alone.
        let later = try await reopened.feedRefreshCandidates(now: Date(), force: true)
        XCTAssertEqual(later.first { $0.url == proxied }?.validators.etag, "new")
    }

    @MainActor
    func testHistoricalV5StoreMigratesFromPreV6BinaryFixture() async throws {
        let fixture = try XCTUnwrap(
            Bundle(for: LibraryStoreIntegrationTests.self)
                .url(forResource: "baseline-v5", withExtension: "store", subdirectory: "Fixtures")
        )
        try FileManager.default.copyItem(at: fixture, to: storeURL)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let episode = try XCTUnwrap(library.allEpisodes.first)
        XCTAssertEqual(episode.title, "Historical episode")
        XCTAssertEqual(episode.progress, 19)
        XCTAssertEqual(library.session.current, episode.id)
        XCTAssertEqual(library.session.queue, [episode.id])
        XCTAssertEqual(library.downloads[episode.id]?.byteCount, 5)
        let account = try await library.syncAccount()
        XCTAssertEqual(account?.actionCursor, 42)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: episode.id)?.listening.passID, episode.listening.passID)
        XCTAssertEqual(reopened.session.queue, [episode.id])
    }

    @MainActor
    func testFailedLocalCheckpointRollsBackAndPublishesNoListeningChange() async throws {
        let saves = SaveFailureSwitch()
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: saves.check)
        let outcome = try await store.follow(podcast)
        let feed = try XCTUnwrap(outcome.newFeedID)
        let id = EpisodeID(feedID: feed, guid: "one")
        let selected = try await store.selectPlaybackEpisode(id)
        let selection = try XCTUnwrap(selected)
        var changes = 0
        store.onListeningStateChanged = { _ in changes += 1 }
        saves.setFailing(true)
        do {
            try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
                token: selection.token, position: 38, mediaDuration: 80,
                occurredAt: Date(), reason: .pause
            ), metadata: PlaybackSessionMetadata(queue: [], rate: 1,
                                                 sleepDeadline: nil, sleepEndEpisode: nil)).value
            XCTFail("Failed save should not commit")
        } catch { }
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(store.episode(id: id)?.progress, 0)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: id)?.progress, 0)
    }

    @MainActor
    func testComposedTransactionFailureDoesNotPersistEarlierRepositoryMutation() async throws {
        let database = LibraryDatabase()
        _ = try await database.open(storeURL: storeURL)
        let value = podcast
        do {
            let _: LibraryDatabaseResult<Void> = try await database.perform { database in
                _ = try database.follow(value)
                throw TestSaveFailure.requested
            }
            XCTFail("The composed operation must fail")
        } catch TestSaveFailure.requested { }
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertTrue(reopened.podcasts.isEmpty)
        XCTAssertTrue(reopened.allEpisodes.isEmpty)
    }

    private func seedLegacyStore(version: Int, url: URL) throws {
        let schema: Schema
        switch version {
        case 1: schema = Schema(versionedSchema: SchemaV1.self)
        case 2: schema = Schema(versionedSchema: SchemaV2.self)
        case 3: schema = Schema(versionedSchema: SchemaV3.self)
        case 4: schema = Schema(versionedSchema: SchemaV4.self)
        default: schema = Schema(versionedSchema: SchemaV5.self)
        }
        let configuration = ModelConfiguration("Library", schema: schema, url: url,
                                               cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        if version == 1 {
            context.insert(SchemaV3.StoredPodcastRecord(
                feedID: "legacy-feed", requestedURL: "https://example.com/legacy.xml",
                effectiveURL: "https://example.com/legacy.xml", title: "Legacy",
                author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
            ))
            let episode = SchemaV2.StoredEpisodeRecord()
            episode.stableID = "11:legacy-feedlegacy"
            episode.feedID = "legacy-feed"
            episode.guid = "legacy"
            episode.title = "Legacy episode"
            episode.enclosureURL = "https://example.com/legacy.mp3"
            episode.progress = 19
            context.insert(episode)
        } else {
            if version == 2 || version == 3 {
                context.insert(SchemaV3.StoredPodcastRecord(
                    feedID: "legacy-feed", requestedURL: "https://example.com/legacy.xml",
                    effectiveURL: "https://example.com/legacy.xml", title: "Legacy",
                    author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
                ))
            } else if version == 4 {
                context.insert(SchemaV4.StoredPodcastRecord(
                    feedID: "legacy-feed", requestedURL: "https://example.com/legacy.xml",
                    effectiveURL: "https://example.com/legacy.xml", title: "Legacy",
                    author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
                ))
            } else {
                context.insert(StoredPodcastRecord(
                    feedID: "legacy-feed", requestedURL: "https://example.com/legacy.xml",
                    effectiveURL: "https://example.com/legacy.xml", title: "Legacy",
                    author: nil, podcastDescription: nil, artworkURL: nil, followedOrder: 0
                ))
            }
            let episode = StoredEpisodeRecord()
            episode.stableID = "11:legacy-feedlegacy"
            episode.feedID = "legacy-feed"
            episode.guid = "legacy"
            episode.title = "Legacy episode"
            episode.enclosureURL = "https://example.com/legacy.mp3"
            episode.progress = 19
            episode.queuePosition = 0
            episode.downloadRelativePath = "downloads/legacy.mp3"
            episode.downloadByteCount = 5
            context.insert(episode)
        }
        let playback = StoredPlaybackRecord()
        playback.currentEpisodeKey = "11:legacy-feedlegacy"
        playback.position = 19
        context.insert(playback)
        if version >= 2 {
            let generation = UUID()
            context.insert(StoredSyncAccountRecord(
                generation: generation, serverURL: "https://sync.example.com",
                username: "legacy", deviceID: "phone", actionCursor: 42
            ))
            context.insert(StoredSyncMarkerRecord(
                markerKey: "legacy-feed", generation: generation,
                domainRaw: GPodderSyncDomain.subscriptions.rawValue,
                entityID: "legacy-feed", modifiedAt: Date()
            ))
        }
        try context.save()
    }

    // MARK: Published slices

    @MainActor
    func testFeedCheckPublishesOnlyTheFeedSchedule() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let published = try await publishedSlices(of: store) {
            _ = try await store.commitFeedRefresh(
                feedID: feedID, outcome: .notModified(FeedResponseMetadata()), at: Date(), alertsAuthorized: false
            )
        }
        XCTAssertEqual(published, ["feedSchedules"])
        XCTAssertNotNil(store.feedSchedules[feedID]?.nextAttemptAt)
    }

    @MainActor
    func testTurningAlertsOnPublishesOnlyTheFeedSchedule() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        _ = try await store.commitFeedRefresh(
            feedID: feedID, outcome: .notModified(FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )
        XCTAssertNotNil(store.feedSchedules[feedID]?.nextAttemptAt)
        let published = try await publishedSlices(of: store) {
            try await store.notificationsChanged(true, for: feedID)
        }
        XCTAssertEqual(published, ["feedSchedules"])
        XCTAssertNil(store.feedSchedules[feedID]?.nextAttemptAt)
    }

    @MainActor
    func testWritingWhatIsAlreadyStoredPublishesNothing() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        try await store.setQueue([EpisodeID(feedID: feedID, guid: "two")])
        let published = try await publishedSlices(of: store) {
            try await store.setQueue([EpisodeID(feedID: feedID, guid: "two")])
        }
        XCTAssertEqual(published, [])
    }

    @MainActor
    func testQueueEditPublishesTheSessionAndThePool() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let published = try await publishedSlices(of: store) {
            try await store.setQueue([EpisodeID(feedID: feedID, guid: "two")])
        }
        // Queued episodes leave the catch-up counts, which travel with the pool.
        XCTAssertEqual(published, ["recent", "session"])
        XCTAssertEqual(store.session.queue, [EpisodeID(feedID: feedID, guid: "two")])
    }

    @MainActor
    func testMarkingPlayedPublishesTheEpisodes() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let published = try await publishedSlices(of: store) {
            try await store.setPlayed(episodeID, isPlayed: true)
        }
        XCTAssertTrue(published.contains("episodes"))
        XCTAssertFalse(published.contains("podcasts"))
        XCTAssertFalse(published.contains("feedSchedules"))
        XCTAssertEqual(store.episode(id: episodeID)?.isPlayed, true)
    }

    @MainActor
    func testRecordingADownloadPublishesTheDownloads() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let outcome = try await store.follow(podcast)
        let feedID = try XCTUnwrap(outcome.newFeedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let published = try await publishedSlices(of: store) {
            try await store.recordDownload(episodeID: episodeID, relativePath: "downloads/one.mp3", byteCount: 12)
        }
        XCTAssertTrue(published.contains("downloads"))
        XCTAssertFalse(published.contains("podcasts"))
        XCTAssertEqual(store.downloads[episodeID]?.byteCount, 12)
    }

    @MainActor
    func testFollowingPublishesPodcastsEpisodesAndSchedule() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let published = try await publishedSlices(of: store) {
            _ = try await store.follow(podcast)
        }
        XCTAssertTrue(published.isSuperset(of: ["podcasts", "episodes", "feedSchedules"]))
        XCTAssertEqual(store.podcasts.count, 1)
        XCTAssertEqual(store.allEpisodes.count, 2)
    }

    // MARK: Patched snapshots

    /// Writes patch the snapshot instead of rebuilding it; the result must match a full rebuild on reopen.
    @MainActor
    func testPatchedSnapshotMatchesAFullRebuild() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let bigOutcome = try await store.follow(episodicPodcast(slug: "big", count: 30, start: start))
        let smallOutcome = try await store.follow(episodicPodcast(slug: "small", count: 4, start: start))
        let big = try XCTUnwrap(bigOutcome.newFeedID)
        let small = try XCTUnwrap(smallOutcome.newFeedID)
        try await store.setPlayed(EpisodeID(feedID: big, guid: "e03"), isPlayed: true)
        try await store.setPlayed(EpisodeID(feedID: small, guid: "e02"), isPlayed: true)
        try await store.setQueue([EpisodeID(feedID: big, guid: "e00"), EpisodeID(feedID: small, guid: "e00")])
        try await store.setQueue([EpisodeID(feedID: big, guid: "e10"), EpisodeID(feedID: small, guid: "e01")])
        try await store.recordDownload(episodeID: EpisodeID(feedID: big, guid: "e20"), relativePath: "d/e20", byteCount: 3)
        try await store.notificationsChanged(true, for: big)
        // A refresh that adds two episodes and reverses the order of the rest.
        let refreshed = episodicPodcast(slug: "big", count: 30, start: start)
        let added = (0..<2).map { index in
            Episode(guid: "new\(index)", title: "New \(index)",
                    enclosureURL: URL(string: "https://example.com/big/new\(index).mp3")!,
                    publicationDate: start.addingTimeInterval(Double(index + 1) * 3_600), duration: 80)
        }
        _ = try await store.commitFeedRefresh(
            feedID: big,
            outcome: .modified(Podcast(
                requestedURL: refreshed.requestedURL, effectiveURL: refreshed.effectiveURL, title: "big",
                episodes: added + refreshed.episodes.reversed()
            ), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )
        let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: big, guid: "new0"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(selected).token, position: 12, mediaDuration: 80, occurredAt: start, reason: .pause
        ), metadata: PlaybackSessionMetadata(queue: store.session.queue, rate: 1.25, sleepDeadline: nil,
                                            sleepEndEpisode: nil)).value
        try await store.unfollow(feedID: small)
        // A periodic checkpoint with a sleep timer, the write playback makes most often.
        let resumed = try await store.selectPlaybackEpisode(EpisodeID(feedID: big, guid: "e01"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(resumed).token, position: 33, mediaDuration: 80, occurredAt: start, reason: .periodic
        ), metadata: PlaybackSessionMetadata(queue: store.session.queue, rate: 1.25,
                                            sleepDeadline: Date(timeIntervalSinceReferenceDate: 1_000),
                                            sleepEndEpisode: nil)).value
        XCTAssertEqual(store.episode(id: EpisodeID(feedID: big, guid: "e01"))?.progress, 33)
        await store.flushPersistence()

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(store.snapshot, reopened.snapshot)
        XCTAssertEqual(store.libraryList, reopened.libraryList)
        XCTAssertEqual(store.recentEpisodeIDs, reopened.recentEpisodeIDs)
        XCTAssertEqual(store.feedSummaries, reopened.feedSummaries)
        XCTAssertEqual(store.allEpisodes.count, 36)
        XCTAssertEqual(store.allEpisodes.map(\.id), reopened.allEpisodes.map(\.id))
    }

    // MARK: Recent pool

    /// Screens reading the recent pool show exactly what they showed reading every episode.
    @MainActor
    func testRecentPoolMatchesTheFullLibraryForHomeAndThePodcastPage() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let home = HomeViewModel()

        XCTAssertEqual(home.continueListening(in: store, current: nil).map(\.id),
                       referenceContinueListening(store))
        XCTAssertEqual(home.newReleases(in: store).map { [$0.episode.id.guid: $0.count] },
                       referenceNewReleases(store).map { [$0.0.guid: $0.1] })
        XCTAssertEqual(home.continueListening(in: store, current: nil).map(\.id.guid), ["e23", "e22", "e21"])
        XCTAssertEqual(home.newReleases(in: store).map { "\($0.podcast.title)/\($0.episode.id.guid)×\($0.count)" },
                       ["quiet/e00×1", "big/e01×11"])
        XCTAssertEqual(PodcastDetailViewModel.latestEpisodes(for: feedID, in: store).map(\.id),
                       RecentEpisodeRules.newestFirst(store.allEpisodes.filter { $0.id.feedID == feedID })
                           .prefix(5).map(\.element.id))
        XCTAssertEqual(store.feedSummaries[feedID]?.total, 30)
        XCTAssertEqual(store.feedSummaries[feedID]?.catchUp, 11)
        XCTAssertLessThan(store.recentEpisodeIDs.count, store.allEpisodes.count)
    }

    @MainActor
    func testAFeedsNewestEpisodesAreItsTenNewestPlayedOrNotAndLatestIsTheirFirstFive() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let expected = RecentEpisodeRules.newestFirst(store.allEpisodes.filter { $0.id.feedID == feedID })
            .prefix(RecentEpisodes.newestPerFeed).map(\.element.id)

        XCTAssertEqual(store.feedSummaries[feedID]?.newest, Array(expected))
        XCTAssertEqual(store.feedSummaries[feedID]?.latest, Array(expected.prefix(RecentEpisodes.latestPerFeed)))
    }

    @MainActor
    func testEpisodesInFeedMatchTheFeedAfterARefreshAddsEpisodes() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var feeds: [FeedID] = []
        for (slug, count) in [("a", 4), ("b", 7), ("c", 1), ("d", 5)] {
            let outcome = try await store.follow(episodicPodcast(slug: slug, count: count, start: start))
            feeds.append(try XCTUnwrap(outcome.newFeedID))
        }
        // A refresh adds episodes to one feed: the library is patched, not rebuilt.
        try await store.commitFeedRefresh(
            feedID: feeds[1], outcome: .modified(episodicPodcast(slug: "b", count: 9, start: start), FeedResponseMetadata()),
            at: start, alertsAuthorized: false
        )

        // The feeds' run of the library is the same for the first and last by feed ID, and every one between.
        for feedID in feeds.sorted(by: { $0.rawValue < $1.rawValue }) {
            XCTAssertEqual(Array(store.episodes(inFeed: feedID)), store.allEpisodes.filter { $0.id.feedID == feedID })
        }
        XCTAssertEqual(store.episodes(inFeed: feeds[1]).count, 9)
        XCTAssertTrue(store.episodes(inFeed: FeedID(rawValue: "no-such-feed")).isEmpty)
    }

    @MainActor
    func testOldQueuedAndDownloadedEpisodesAreInThePool() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let pool = Set(store.recentEpisodeIDs)
        XCTAssertTrue(pool.contains(EpisodeID(feedID: feedID, guid: "e27")))
        XCTAssertTrue(pool.contains(EpisodeID(feedID: feedID, guid: "e28")))
        XCTAssertTrue(pool.contains(try XCTUnwrap(store.session.current)))
    }

    @MainActor
    func testAnEpisodeLeavesThePoolWhenUnqueuedAndIsStillFound() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let old = EpisodeID(feedID: feedID, guid: "e27")
        try await store.setQueue([])
        XCTAssertFalse(store.recentEpisodeIDs.contains(old))
        XCTAssertEqual(store.episode(id: old)?.id, old)
    }

    @MainActor
    func testContinueListeningLeavesOutQueuedEpisodes() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let home = HomeViewModel()
        let changed = ChangedSlices()
        withObservationTracking { _ = home.continueListening(in: store, current: nil) } onChange: {
            changed.insert("continueListening")
        }
        // Already in the pool as in progress, so only the queue tells Home to redraw.
        try await store.setQueue(store.session.queue + [EpisodeID(feedID: feedID, guid: "e22")])
        XCTAssertEqual(changed.names, ["continueListening"])
        XCTAssertEqual(home.continueListening(in: store, current: nil).map(\.id.guid), ["e23", "e21", "e20"])
        XCTAssertEqual(home.continueListening(in: store, current: nil).map(\.id),
                       referenceContinueListening(store))
    }

    @MainActor
    func testMarkingTheNewestListenedPlayedKeepsHomeInParity() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        try await store.setPlayed(EpisodeID(feedID: feedID, guid: "e12"), isPlayed: true)
        let home = HomeViewModel()
        XCTAssertEqual(home.continueListening(in: store, current: nil).map(\.id),
                       referenceContinueListening(store))
        XCTAssertEqual(home.newReleases(in: store).map { [$0.episode.id.guid: $0.count] },
                       referenceNewReleases(store).map { [$0.0.guid: $0.1] })
    }

    @MainActor
    func testPeriodicCheckpointPublishesTheEpisodesAndSessionButNotThePool() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: feedID, guid: "e29"))
        let selection = try XCTUnwrap(selected)
        let metadata = PlaybackSessionMetadata(
            queue: store.session.queue, rate: 1, sleepDeadline: nil, sleepEndEpisode: nil
        )
        let published = try await publishedSlices(of: store) {
            try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
                token: selection.token, position: 30, mediaDuration: 80, occurredAt: Date(), reason: .periodic
            ), metadata: metadata).value
        }
        XCTAssertEqual(published, ["episodes", "session"])
    }

    /// Progress on the playing episode notifies screens showing it, not those showing other episodes or Home.
    @MainActor
    func testPeriodicCheckpointNotifiesOnlyThePlayingEpisode() async throws {
        let (store, feedID, _) = try await libraryBeyondThePoolLimits()
        let playing = EpisodeID(feedID: feedID, guid: "e29")
        let selected = try await store.selectPlaybackEpisode(playing)
        let selection = try XCTUnwrap(selected)
        let changed = ChangedSlices()
        let home = HomeViewModel()
        let reads: [(String, () -> Void)] = [
            ("playing", { _ = store.episode(id: playing) }),
            ("other", { _ = store.episode(id: EpisodeID(feedID: feedID, guid: "e05")) }),
            ("continueListening", { _ = home.continueListening(in: store, current: playing) }),
            ("newReleases", { _ = home.newReleases(in: store) }),
            ("podcastPage", { _ = PodcastDetailViewModel.latestEpisodes(for: feedID, in: store) })
        ]
        for (name, read) in reads {
            withObservationTracking(read) { changed.insert(name) }
        }
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: selection.token, position: 30, mediaDuration: 80, occurredAt: Date(), reason: .periodic
        ), metadata: PlaybackSessionMetadata(
            queue: store.session.queue, rate: 1, sleepDeadline: nil, sleepEndEpisode: nil
        )).value
        XCTAssertEqual(changed.names, ["playing"])
        XCTAssertEqual(store.episode(id: playing)?.progress, 30)
    }

    @MainActor
    func testLookingUpAnEpisodeThatArrivesLaterIsNotified() async throws {
        let store = try await LibraryStore.open(inMemory: true)
        let changed = ChangedSlices()
        let missing = EpisodeID(feedID: FeedID(rawValue: "unknown"), guid: "one")
        withObservationTracking({ _ = store.episode(id: missing) }, onChange: { changed.insert("lookup") })
        _ = try await store.follow(podcast)
        XCTAssertEqual(changed.names, ["lookup"])
    }

    /// Feed "big": 30 episodes, e00 newest. e12...e23 are part-listened (more than the pool keeps), so e00...e11
    /// are new; e00 is queued, so e01 is the release. e27 is queued and e28 downloaded, both long past the latest
    /// five. e29 is current. Feed "quiet" has e01 part-listened, so e00 is its release.
    @MainActor
    private func libraryBeyondThePoolLimits() async throws -> (LibraryStore, FeedID, FeedID) {
        let store = try await LibraryStore.open(inMemory: true)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let bigOutcome = try await store.follow(episodicPodcast(slug: "big", count: 30, start: start))
        let quietOutcome = try await store.follow(episodicPodcast(slug: "quiet", count: 3, start: start))
        let big = try XCTUnwrap(bigOutcome.newFeedID)
        let quiet = try XCTUnwrap(quietOutcome.newFeedID)
        let metadata = PlaybackSessionMetadata(queue: [], rate: 1, sleepDeadline: nil, sleepEndEpisode: nil)
        let quietSelected = try await store.selectPlaybackEpisode(EpisodeID(feedID: quiet, guid: "e01"))
        try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
            token: try XCTUnwrap(quietSelected).token, position: 10, mediaDuration: 80,
            occurredAt: start.addingTimeInterval(-3_600), reason: .pause
        ), metadata: metadata).value
        for (offset, index) in (12...23).enumerated() {
            let selected = try await store.selectPlaybackEpisode(EpisodeID(feedID: big, guid: String(format: "e%02d", index)))
            let selection = try XCTUnwrap(selected)
            try await store.enqueuePlaybackCheckpoint(PlaybackCheckpoint(
                token: selection.token, position: 10, mediaDuration: 80,
                occurredAt: start.addingTimeInterval(Double(offset) * 60), reason: .pause
            ), metadata: metadata).value
        }
        _ = try await store.selectPlaybackEpisode(EpisodeID(feedID: big, guid: "e29"))
        try await store.setQueue([EpisodeID(feedID: big, guid: "e00"), EpisodeID(feedID: big, guid: "e27")])
        try await store.recordDownload(
            episodeID: EpisodeID(feedID: big, guid: "e28"), relativePath: "downloads/e28.mp3", byteCount: 1
        )
        return (store, big, quiet)
    }

    private func episodicPodcast(slug: String, count: Int, start: Date) -> Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/\(slug).xml")!,
            effectiveURL: URL(string: "https://example.com/\(slug).xml")!,
            title: slug,
            episodes: (0..<count).map { index in
                Episode(
                    guid: String(format: "e%02d", index), title: "Episode \(index)",
                    enclosureURL: URL(string: "https://example.com/\(slug)/\(index).mp3")!,
                    publicationDate: start.addingTimeInterval(-Double(index) * 86_400), duration: 80
                )
            }
        )
    }

    /// Home's Continue Listening computed from every episode, as before the pool.
    @MainActor
    private func referenceContinueListening(_ store: LibraryStore) -> [EpisodeID] {
        let followed = Set(store.podcasts.map(\.feedID))
        let scheduled = store.session.scheduledEpisodeIDs
        return store.allEpisodes
            .filter { followed.contains($0.id.feedID) && $0.isListened && !$0.isPlayed && !scheduled.contains($0.id) }
            .sorted {
                ($0.lastListenedAt ?? .distantPast, $0.publicationDate ?? .distantPast, $0.id.guid)
                    > ($1.lastListenedAt ?? .distantPast, $1.publicationDate ?? .distantPast, $1.id.guid)
            }
            .prefix(3)
            .map(\.id)
    }

    /// Home's New Releases computed from every episode, as before the pool.
    @MainActor
    private func referenceNewReleases(_ store: LibraryStore) -> [(EpisodeID, Int)] {
        let followed = Set(store.podcasts.map(\.feedID))
        var releases: [(EpisodeID, Int)] = []
        var indices: [FeedID: Int] = [:]
        for episode in RecentEpisodeRules.newEpisodes(
            store.allEpisodes.filter { followed.contains($0.id.feedID) },
            excluding: store.session.scheduledEpisodeIDs
        ) {
            if let index = indices[episode.id.feedID] {
                releases[index].1 += 1
            } else {
                indices[episode.id.feedID] = releases.count
                releases.append((episode.id, 1))
            }
        }
        return releases
    }

    /// Which slices notified their observers while `work` ran.
    @MainActor
    private func publishedSlices(
        of store: LibraryStore, during work: () async throws -> Void
    ) async throws -> Set<String> {
        let changed = ChangedSlices()
        let slices: [(String, () -> Void)] = [
            ("podcasts", { _ = store.podcasts }),
            ("feedSchedules", { _ = store.feedSchedules }),
            ("episodes", { _ = store.allEpisodes }),
            ("recent", { _ = store.recentEpisodeIDs }),
            ("downloads", { _ = store.downloads }),
            ("session", { _ = store.session })
        ]
        for (name, read) in slices {
            withObservationTracking(read) { changed.insert(name) }
        }
        try await work()
        return changed.names
    }

    /// Show notes are read at the last commit, beside the transaction queue: a write still saving (a feed
    /// refresh on a cold start) doesn't hold the player or an episode's details back.
    @MainActor
    func testShowNotesDontWaitForAWriteInProgress() async throws {
        let holding = Mutex(false)
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            guard holding.withLock({ $0 }) else { return }
            held.signal()
            release.wait()
        })
        let feed = Podcast(
            requestedURL: podcast.requestedURL, effectiveURL: podcast.effectiveURL, title: podcast.title,
            episodes: [Episode(guid: "one", title: "One", description: "Notes for one",
                               enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 80)]
        )
        let followed = try await store.follow(feed)
        let feedID = try XCTUnwrap(followed.newFeedID)
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        holding.withLock { $0 = true }
        let write = Task { try await store.setPlayed(episodeID, isPlayed: true) }
        await Task.detached { Self.block(on: held) }.value
        let notes = await store.episodeNotes(id: episodeID)
        let matches = await store.episodeIDs(in: feedID, notesContaining: "notes for")
        holding.withLock { $0 = false }
        release.signal()
        try await write.value
        XCTAssertEqual(notes, "Notes for one")
        XCTAssertEqual(matches, [episodeID])
    }

    private nonisolated static func block(on semaphore: DispatchSemaphore) { semaphore.wait() }

    private var podcast: Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/feed.xml")!,
            title: "Example",
            episodes: [
                Episode(guid: "one", title: "One",
                        enclosureURL: URL(string: "https://example.com/one.mp3")!, duration: 80),
                Episode(guid: "two", title: "Two",
                        enclosureURL: URL(string: "https://example.com/two.mp3")!, duration: 80)
            ]
        )
    }
}

private final class ChangedSlices: Sendable {
    private let storage = Mutex<Set<String>>([])
    var names: Set<String> { storage.withLock { $0 } }
    func insert(_ name: String) { storage.withLock { _ = $0.insert(name) } }
}
