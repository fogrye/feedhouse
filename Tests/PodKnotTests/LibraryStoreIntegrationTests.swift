import Foundation
import Dispatch
import Synchronization
import XCTest
@testable import PodKnot
import PodKnotCore
import SwiftData

final class LibraryStoreIntegrationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
    }

    @MainActor
    func testExplicitSaveAndReloadRestoresFollowQueueCurrentPositionAndDownloadMetadata() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let outcome = try await store.follow(podcast)
        guard case let .followed(feedID) = outcome else { return XCTFail("Expected a new follow") }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")

        try await store.setPlayback(current: first, position: 42)
        try await store.setQueue([second])
        try await store.recordDownload(episodeID: first, relativePath: "downloads/one.mp3", byteCount: 123)
        let expected = store.snapshot

        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot, expected)
    }

    @MainActor
    func testListeningDateTracksLocalSelectionAndProgressWithoutOtherLibraryMutations() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        XCTAssertNil(store.episode(id: first)?.lastListenedAt)

        try await store.setPlayback(current: first, position: 0)
        let selectedAt = try XCTUnwrap(store.episode(id: first)?.lastListenedAt)
        XCTAssertEqual(store.episode(id: first)?.progress, 0)
        XCTAssertNil(store.episode(id: second)?.lastListenedAt)

        try await store.setQueue([second])
        try await store.setPlayback(current: first, position: 0)
        XCTAssertEqual(store.episode(id: first)?.lastListenedAt, selectedAt)

        try await store.setPlayback(current: first, position: 12)
        let progressedAt = try XCTUnwrap(store.episode(id: first)?.lastListenedAt)
        XCTAssertGreaterThanOrEqual(progressedAt, selectedAt)
        XCTAssertEqual(store.episode(id: first)?.progress, 12)
        try await store.setPlayed(first, isPlayed: true)
        XCTAssertEqual(store.episode(id: first)?.lastListenedAt, progressedAt)
        XCTAssertNil(store.episode(id: second)?.lastListenedAt)

        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.episode(id: first)?.lastListenedAt, progressedAt)
        XCTAssertNil(reloaded.episode(id: second)?.lastListenedAt)
    }

    @MainActor
    func testLibraryNewCountStopsAtFirstPartiallyPlayedEpisodeAndUpdatesOnRefresh() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        let episodes = (1 ... 4).map { number in
            Episode(
                guid: "episode-\(number)",
                title: "Episode \(number)",
                enclosureURL: URL(string: "https://example.com/episode-\(number).mp3")!,
                publicationDate: Date(timeIntervalSince1970: TimeInterval(number * 86_400)),
                duration: 60
            )
        }
        let feed = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.effectiveURL,
            title: podcast.title,
            episodes: episodes
        )
        guard case let .followed(feedID) = try await store.follow(feed) else {
            return XCTFail("Expected a new follow")
        }
        XCTAssertNil(store.libraryList.recentUnplayedCountByFeed[feedID])
        XCTAssertTrue(RecentEpisodeRules.newEpisodes(store.snapshot.episodes, excluding: nil).isEmpty)

        let oldest = EpisodeID(feedID: feedID, guid: "episode-1")
        try await store.setPlayback(current: oldest, position: 0)
        XCTAssertNil(store.libraryList.recentUnplayedCountByFeed[feedID])
        XCTAssertTrue(RecentEpisodeRules.newEpisodes(store.snapshot.episodes, excluding: oldest).isEmpty)
        try await store.setPlayback(current: oldest, position: 12)
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 3)
        XCTAssertEqual(RecentEpisodeRules.newEpisodes(store.snapshot.episodes, excluding: oldest).count, 3)

        let middle = EpisodeID(feedID: feedID, guid: "episode-2")
        try await store.setPlayback(current: middle, position: 12)
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 2)
        try await store.setPlayback(current: middle, position: 20)
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 2)

        let newest = EpisodeID(feedID: feedID, guid: "episode-4")
        try await store.setPlayed(newest, isPlayed: true)
        XCTAssertNil(store.libraryList.recentUnplayedCountByFeed[feedID])
        try await store.setPlayed(newest, isPlayed: false)
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 2)

        await store.refreshFollowedPodcasts { _ in
            Podcast(
                requestedURL: feed.requestedURL,
                effectiveURL: feed.effectiveURL,
                title: feed.title,
                episodes: episodes + [Episode(
                    guid: "episode-5",
                    title: "Episode 5",
                    enclosureURL: URL(string: "https://example.com/episode-5.mp3")!,
                    publicationDate: Date(timeIntervalSince1970: 5 * 86_400),
                    duration: 60
                )]
            )
        }
        XCTAssertEqual(store.libraryList.recentUnplayedCountByFeed[feedID], 3)
    }

    @MainActor
    func testCreatesParentDirectoryForNestedPersistentStore() async throws {
        let nestedStoreURL = directory
            .appendingPathComponent("nested")
            .appendingPathComponent("stores")
            .appendingPathComponent("library.store")
        let parentDirectory = nestedStoreURL.deletingLastPathComponent()
        var isDirectory: ObjCBool = false

        XCTAssertFalse(FileManager.default.fileExists(atPath: parentDirectory.path))
        _ = try await LibraryStore.open(storeURL: nestedStoreURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    @MainActor
    func testRedirectAliasesDeduplicateWithoutChangingStableFeedID() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else { return XCTFail("Expected a new follow") }
        let alias = Podcast(
            requestedURL: URL(string: "https://example.com/redirect.xml")!,
            effectiveURL: URL(string: "https://example.com/redirect.xml")!,
            title: "Example",
            episodes: []
        )

        let aliasOutcome = try await store.follow(alias)
        XCTAssertEqual(aliasOutcome, .alreadyFollowing(feedID))
        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.podcasts.map(\.feedID), [feedID])
    }

    @MainActor
    func testDuplicateFollowDoesNotDuplicateRows() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else { return XCTFail("Expected a new follow") }

        let duplicateOutcome = try await store.follow(podcast)
        XCTAssertEqual(duplicateOutcome, .alreadyFollowing(feedID))
        XCTAssertEqual(store.snapshot.podcasts.map(\.feedID), [feedID])
    }

    @MainActor
    func testRefreshUpdatesExistingEpisodeChaptersWithoutLosingPlaybackState() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        try await store.setPlayback(current: episodeID, position: 42)
        let listenedAt = try XCTUnwrap(store.episode(id: episodeID)?.lastListenedAt)
        let refreshed = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.effectiveURL,
            title: podcast.title,
            episodes: [
                Episode(
                    guid: "one",
                    title: "One",
                    enclosureURL: URL(string: "https://example.com/one.mp3")!,
                    duration: 60,
                    chapters: [Chapter(title: "Opening", startTime: 0)]
                )
            ]
        )

        await store.refreshFollowedPodcasts { url in
            XCTAssertEqual(url, self.podcast.requestedURL)
            return refreshed
        }

        XCTAssertEqual(store.episode(id: episodeID)?.chapters, refreshed.episodes[0].chapters)
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 42)
        XCTAssertEqual(store.episode(id: episodeID)?.lastListenedAt, listenedAt)
        XCTAssertEqual(store.snapshot.current, episodeID)
        XCTAssertEqual(store.snapshot.position, 42)
    }

    @MainActor
    func testPodcastMetadataSurvivesFollowRefreshUnfollowRefollowAndReopen() async throws {
        let categories = [
            PodcastCategory(name: "Design", parent: "Arts"),
            PodcastCategory(name: "How To", parent: "Education")
        ]
        let initial = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.effectiveURL,
            title: "Metadata",
            websiteURL: URL(string: "https://example.com/show"),
            categories: categories,
            copyright: "Copyright 2026",
            episodes: podcast.episodes
        )
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(initial) else {
            return XCTFail("Expected a new follow")
        }
        XCTAssertEqual(store.podcast(feedID: feedID)?.categories, categories)
        XCTAssertEqual(store.podcast(feedID: feedID)?.websiteURL, initial.websiteURL)
        XCTAssertEqual(store.podcast(feedID: feedID)?.copyright, "Copyright 2026")

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.categories, categories)
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.websiteURL, initial.websiteURL)
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.copyright, "Copyright 2026")

        let updatedCategories = [
            PodcastCategory(name: "Technology"),
            PodcastCategory(name: "Books", parent: "Arts")
        ]
        let refreshed = Podcast(
            requestedURL: initial.requestedURL,
            effectiveURL: initial.effectiveURL,
            title: "Updated metadata",
            websiteURL: URL(string: "https://example.com/new-show"),
            categories: updatedCategories,
            copyright: "New rights holder",
            episodes: initial.episodes
        )
        await reopened.refreshFollowedPodcasts { _ in refreshed }
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.categories, updatedCategories)
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.websiteURL, refreshed.websiteURL)
        XCTAssertEqual(reopened.podcast(feedID: feedID)?.copyright, "New rights holder")

        try await reopened.unfollow(feedID: feedID)
        XCTAssertTrue(reopened.snapshot.podcasts.isEmpty)
        let unfollowed = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertTrue(unfollowed.snapshot.podcasts.isEmpty)
        let persisted = try persistedPodcastMetadata()
        XCTAssertEqual(persisted.categories, updatedCategories)
        XCTAssertEqual(persisted.websiteURL, refreshed.websiteURL)
        XCTAssertEqual(persisted.copyright, "New rights holder")
        let refollowOutcome = try await unfollowed.follow(refreshed)
        XCTAssertEqual(refollowOutcome, .followed(feedID))
        let refollowed = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(refollowed.podcast(feedID: feedID)?.categories, updatedCategories)
        XCTAssertEqual(refollowed.podcast(feedID: feedID)?.websiteURL, refreshed.websiteURL)
        XCTAssertEqual(refollowed.podcast(feedID: feedID)?.copyright, "New rights holder")

        let cleared = Podcast(
            requestedURL: initial.requestedURL,
            effectiveURL: initial.effectiveURL,
            title: "No metadata",
            episodes: initial.episodes
        )
        try await refollowed.commitHydratedPodcast(cleared, feedID: feedID, metadata: FeedResponseMetadata())
        let clearedReopen = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(clearedReopen.podcast(feedID: feedID)?.categories, [])
        XCTAssertNil(clearedReopen.podcast(feedID: feedID)?.websiteURL)
        XCTAssertNil(clearedReopen.podcast(feedID: feedID)?.copyright)
    }

    @MainActor
    func testHydrationAndPlaybackSnapshotMatchesPersistedLibrary() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected first follow")
        }
        let second = Podcast(
            requestedURL: URL(string: "https://other.example/feed.xml")!,
            effectiveURL: URL(string: "https://other.example/feed.xml")!,
            title: "Other",
            episodes: [Episode(
                guid: "other",
                title: "Other episode",
                enclosureURL: URL(string: "https://other.example/other.mp3")!
            )]
        )
        guard case let .followed(secondFeedID) = try await store.follow(second) else {
            return XCTFail("Expected second follow")
        }
        let current = EpisodeID(feedID: feedID, guid: "one")
        let queued = EpisodeID(feedID: secondFeedID, guid: "other")
        let initialPlaybackSave = store.enqueuePlaybackState(
            current: current,
            position: 42,
            queue: [queued],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        try await initialPlaybackSave.value
        let refreshed = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.effectiveURL,
            title: "Refreshed",
            episodes: podcast.episodes + [Episode(
                guid: "three",
                title: "Third",
                enclosureURL: URL(string: "https://example.com/three.mp3")!,
                chapters: [Chapter(title: "Opening", startTime: 0)]
            )]
        )
        try await store.commitHydratedPodcast(refreshed, feedID: feedID, metadata: FeedResponseMetadata())
        let refreshedPlaybackSave = store.enqueuePlaybackState(
            current: current,
            position: 48,
            queue: [queued],
            rate: 1.25,
            sleepDeadline: nil,
            sleepEndEpisode: nil
        )
        try await refreshedPlaybackSave.value

        try await store.setPlayed(current, isPlayed: true)
        try await store.recordDownload(episodeID: current, relativePath: "one.mp3", byteCount: 128)

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(store.snapshot, reopened.snapshot)
    }

    @MainActor
    func testFeedRetryAfterPersistsAndSuppressesHydrationUntilDue() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let retryAfter = Date(timeIntervalSince1970: 2_000)
        try await store.commitFeedRetryAfter(feedID: feedID, retryAfter: retryAfter)

        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        let beforeDue = try await reloaded.hydrationCandidates(now: retryAfter.addingTimeInterval(-1))
        XCTAssertTrue(beforeDue.isEmpty)
        let afterDue = try await reloaded.hydrationCandidates(now: retryAfter.addingTimeInterval(1))
        XCTAssertEqual(afterDue.map(\.feedID), [feedID])
    }


    @MainActor
    func testUnfollowPersistsAndRefollowReusesFeedIDAndRetainedState() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.follow(podcast) else { return XCTFail("Expected a new follow") }
        let first = EpisodeID(feedID: feedID, guid: "one")
        let second = EpisodeID(feedID: feedID, guid: "two")
        let localFile = directory.appendingPathComponent("downloads/one.mp3")
        try FileManager.default.createDirectory(
            at: localFile.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("audio".utf8).write(to: localFile)

        try await store.setPlayback(current: first, position: 42)
        let listenedAt = try XCTUnwrap(store.episode(id: first)?.lastListenedAt)
        try await store.setQueue([second])
        try await store.recordDownload(episodeID: first, relativePath: "downloads/one.mp3", byteCount: 5)
        try await store.unfollow(feedID: feedID)

        let unfollowed = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertTrue(unfollowed.snapshot.podcasts.isEmpty)
        assertRetainedState(unfollowed, first: first, second: second, localFile: localFile)
        XCTAssertEqual(unfollowed.episode(id: first)?.lastListenedAt, listenedAt)

        let requestedAlias = Podcast(
            requestedURL: podcast.requestedURL,
            effectiveURL: podcast.requestedURL,
            title: podcast.title,
            episodes: []
        )
        let requestedOutcome = try await unfollowed.follow(requestedAlias)
        XCTAssertEqual(requestedOutcome, .followed(feedID))
        try await unfollowed.unfollow(feedID: feedID)

        let effectiveAlias = Podcast(
            requestedURL: podcast.effectiveURL,
            effectiveURL: podcast.effectiveURL,
            title: podcast.title,
            episodes: []
        )
        let effectiveOutcome = try await unfollowed.follow(effectiveAlias)
        XCTAssertEqual(effectiveOutcome, .followed(feedID))

        let reloaded = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reloaded.snapshot.podcasts.map(\.feedID), [feedID])
        assertRetainedState(reloaded, first: first, second: second, localFile: localFile)
        XCTAssertEqual(reloaded.episode(id: first)?.lastListenedAt, listenedAt)
    }
    @MainActor
    func testMigratesV1StoreWithoutChangingLibraryData() async throws {
        try seedLegacyStore(schema: Schema(versionedSchema: SchemaV1.self), includesSyncAccount: false)

        let migrated = try await LibraryStore.open(storeURL: storeURL)

        XCTAssertEqual(migrated.snapshot.podcasts.map(\.title), ["Legacy"])
        XCTAssertEqual(migrated.snapshot.episodes.map(\.title), ["Legacy episode"])
        XCTAssertNil(migrated.snapshot.episodes.first?.lastListenedAt)
        let account = try await migrated.syncAccount()
        let markers = try await migrated.syncMarkers()
        let cursors = try await migrated.podcastActionCursors()
        XCTAssertNil(account)
        XCTAssertTrue(markers.isEmpty)
        XCTAssertTrue(cursors.isEmpty)
    }

    @MainActor
    func testMigratesV2StorePreservingEpisodesAndSyncAccount() async throws {
        try seedLegacyStore(schema: Schema(versionedSchema: SchemaV2.self), includesSyncAccount: true)

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(migrated.snapshot.podcasts.map(\.title), ["Legacy"])
        XCTAssertEqual(migrated.snapshot.episodes.map(\.title), ["Legacy episode"])
        XCTAssertEqual(migrated.snapshot.current, EpisodeID(feedID: FeedID(rawValue: "legacy-feed"), guid: "legacy"))
        XCTAssertEqual(migrated.snapshot.position, 19)
        XCTAssertEqual(migrated.snapshot.episodes.first?.progress, 19)
        XCTAssertNil(migrated.snapshot.episodes.first?.lastListenedAt)
        let account = try await migrated.syncAccount()
        XCTAssertEqual(account?.username, "legacy-user")
        XCTAssertEqual(account?.actionCursor, 42)

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.snapshot.episodes.map(\.title), ["Legacy episode"])
        XCTAssertEqual(reopened.snapshot.position, 19)
        let reopenedAccount = try await reopened.syncAccount()
        XCTAssertEqual(reopenedAccount?.actionCursor, 42)
    }

    @MainActor
    func testMigratesV3PodcastMetadataAsEmptyAndRetainsExistingData() async throws {
        try seedLegacyStore(
            schema: Schema(versionedSchema: SchemaV3.self),
            includesSyncAccount: true,
            usesV3Episode: true
        )
        let migrated = try await LibraryStore.open(storeURL: storeURL)
        let legacy = try XCTUnwrap(migrated.snapshot.podcasts.first)
        XCTAssertEqual(legacy.title, "Legacy")
        XCTAssertEqual(legacy.categories, [])
        XCTAssertNil(legacy.websiteURL)
        XCTAssertNil(legacy.copyright)
        XCTAssertEqual(migrated.snapshot.episodes.map(\.title), ["Legacy episode"])
        XCTAssertEqual(migrated.snapshot.position, 19)
        let account = try await migrated.syncAccount()
        XCTAssertEqual(account?.actionCursor, 42)

        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.snapshot.podcasts.first?.categories, [])
        XCTAssertNil(reopened.snapshot.podcasts.first?.websiteURL)
        XCTAssertNil(reopened.snapshot.podcasts.first?.copyright)
        XCTAssertEqual(reopened.snapshot.episodes.map(\.title), ["Legacy episode"])
    }
    @MainActor
    func testMigratesV4PodcastWithoutWebsite() async throws {
        let schema = Schema(versionedSchema: SchemaV4.self)
        let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(SchemaV4.StoredPodcastRecord(
            feedID: "v4-feed",
            requestedURL: "https://example.com/v4.xml",
            effectiveURL: "https://example.com/v4.xml",
            title: "Existing show",
            author: nil,
            podcastDescription: nil,
            artworkURL: nil,
            followedOrder: 0
        ))
        try context.save()

        let migrated = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(migrated.snapshot.podcasts.first?.title, "Existing show")
        XCTAssertNil(migrated.snapshot.podcasts.first?.websiteURL)
    }


    @MainActor
    func testLegacyImportPreservesLibraryCreatesExactSyncRowsAndIsIdempotent() async throws {
        let store = try await LibraryStore.open(storeURL: storeURL)
        guard case let .followed(feedID) = try await store.applyRemoteFollow(podcast) else {
            return XCTFail("Expected follow")
        }
        let suiteName = "LibraryStoreIntegrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.set("https://sync.example.com", forKey: "gpodder.serverURL")
        defaults.set("user", forKey: "gpodder.username")
        defaults.set("phone", forKey: "gpodder.deviceID")
        let legacyDirectory = directory.appendingPathComponent("gpodder")
        try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        let action = GPodderEpisodeAction(
            podcast: podcast.requestedURL.absoluteString,
            episode: "https://example.com/one.mp3",
            guid: "one",
            action: "play",
            timestamp: 12,
            position: 23,
            total: 60
        )
        var state = IntegrationLegacyState(
            subscriptionCursor: 18,
            actionCursor: 19,
            lastSuccessfulSync: Date(timeIntervalSince1970: 20)
        )
        state.pendingSubscriptionIntents = [
            IntegrationSubscriptionIntent(
                eventID: "subscription",
                generation: 1,
                podcast: podcast.requestedURL.absoluteString,
                operation: .follow
            )
        ]
        state.pendingEpisodeActions = [
            IntegrationPendingAction(eventID: "action", generation: 2, action: action)
        ]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        try encoder.encode(state).write(to: legacyDirectory.appendingPathComponent("state.json"))
        try JSONEncoder().encode([
            IntegrationEpisodeJournalEntry(eventID: "duplicate", journalGeneration: 1, action: action)
        ]).write(to: legacyDirectory.appendingPathComponent("episode-actions.json"))
        try Data("[]".utf8).write(to: legacyDirectory.appendingPathComponent("subscription-intents.json"))
        let secrets = IntegrationSecrets()
        try secrets.set("password-secret", for: "password")
        let stateStore = GPodderStateStore(
            defaultsSuiteName: suiteName,
            secrets: secrets,
            directory: legacyDirectory
        )

        try await store.importLegacySyncState(from: stateStore)
        let firstMarkers = try await store.syncMarkers()
        try await store.importLegacySyncState(from: stateStore)

        let credentials = try await stateStore.credentials()
        XCTAssertEqual(store.snapshot.podcasts.map(\.feedID), [feedID])
        let maybeAccount = try await store.syncAccount()
        let account = try XCTUnwrap(maybeAccount)
        XCTAssertEqual(account.serverURL, URL(string: "https://sync.example.com")!)
        XCTAssertEqual(account.username, "user")
        XCTAssertEqual(account.deviceID, "phone")
        XCTAssertEqual(account.subscriptionCursor, 18)
        XCTAssertEqual(account.actionCursor, 19)
        XCTAssertEqual(account.lastSuccessfulSync, Date(timeIntervalSince1970: 20))
        XCTAssertEqual(firstMarkers.count, 2)
        let markersAfterImport = try await store.syncMarkers()
        XCTAssertEqual(markersAfterImport, firstMarkers)
        let actionCursors = try await store.podcastActionCursors()
        XCTAssertTrue(actionCursors.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyDirectory.appendingPathComponent("state.json").path))
        XCTAssertNil(defaults.string(forKey: "gpodder.serverURL"))
        XCTAssertEqual(credentials.password, "password-secret")
        defaults.removePersistentDomain(forName: suiteName)
    }

    @MainActor
    func testBlockedSaveLeavesMainActorResponsiveAndPublishesOnlyCommittedState() async throws {
        let gate = BoundedSaveGate()
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            try gate.intercept()
        })
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let previous = store.snapshot
        gate.arm()
        let save = Task { try await store.setPlayed(episodeID, isPlayed: true) }
        defer { gate.release() }

        let entered = await Task.detached { gate.waitUntilEntered() }.value
        XCTAssertTrue(entered, "The database save should enter the bounded gate")
        XCTAssertTrue(gate.isBlocked, "The main actor must run while the save is still blocked")
        XCTAssertEqual(store.snapshot, previous)
        gate.release()

        try await save.value
        XCTAssertEqual(store.episode(id: episodeID)?.progress, 60)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.episode(id: episodeID)?.progress, 60)
    }

    @MainActor
    func testFailedPlayedSaveRollsBackVisibleAndDurableProgressAndSyncMarker() async throws {
        let failSave = Mutex(false)
        let store = try await LibraryStore.open(storeURL: storeURL, saveHook: {
            if failSave.withLock({ $0 }) { throw IntegrationSaveFailure.requested }
        })
        _ = try await store.configureSyncAccount(
            serverURL: URL(string: "https://sync.example.com")!,
            username: "user",
            deviceID: "phone"
        )
        guard case let .followed(feedID) = try await store.follow(podcast) else {
            return XCTFail("Expected a new follow")
        }
        let episodeID = EpisodeID(feedID: feedID, guid: "one")
        let previous = store.snapshot
        let markersBefore = try await store.syncMarkers()
        var notifications = 0
        store.onSyncNeeded = { _, _ in notifications += 1 }
        failSave.withLock { $0 = true }

        do {
            try await store.setPlayed(episodeID, isPlayed: true)
            XCTFail("Expected the save to fail")
        } catch {
            XCTAssertEqual(error as? LibraryStoreError, .saveFailed)
        }
        XCTAssertEqual(notifications, 0)
        XCTAssertEqual(store.snapshot, previous)
        let markersAfter = try await store.syncMarkers()
        XCTAssertEqual(markersAfter, markersBefore)
        let reopened = try await LibraryStore.open(storeURL: storeURL)
        XCTAssertEqual(reopened.snapshot, previous)
        let reopenedMarkers = try await reopened.syncMarkers()
        XCTAssertEqual(reopenedMarkers, markersBefore)
    }

    private func seedLegacyStore(
        schema: Schema,
        includesSyncAccount: Bool,
        usesV3Episode: Bool = false
    ) throws {
        let configuration = ModelConfiguration(
            "Library",
            schema: schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let podcast = SchemaV3.StoredPodcastRecord(
            feedID: "legacy-feed",
            requestedURL: "https://example.com/legacy.xml",
            effectiveURL: "https://example.com/legacy.xml",
            title: "Legacy",
            author: nil,
            podcastDescription: nil,
            artworkURL: nil,
            followedOrder: 0
        )
        let episode = usesV3Episode ? nil : SchemaV2.StoredEpisodeRecord()
        let v3Episode = usesV3Episode ? StoredEpisodeRecord() : nil
        if let episode {
            episode.stableID = "11:legacy-feedlegacy"
            episode.feedID = "legacy-feed"
            episode.guid = "legacy"
            episode.title = "Legacy episode"
            episode.enclosureURL = "https://example.com/legacy.mp3"
            if includesSyncAccount { episode.progress = 19 }
            context.insert(episode)
        }
        if let v3Episode {
            v3Episode.stableID = "11:legacy-feedlegacy"
            v3Episode.feedID = "legacy-feed"
            v3Episode.guid = "legacy"
            v3Episode.title = "Legacy episode"
            v3Episode.enclosureURL = "https://example.com/legacy.mp3"
            v3Episode.progress = 19
            context.insert(v3Episode)
        }
        if includesSyncAccount {
            let playback = StoredPlaybackRecord()
            playback.currentEpisodeKey = "11:legacy-feedlegacy"
            playback.position = 19
            context.insert(playback)
        }
        if includesSyncAccount {
            context.insert(StoredSyncAccountRecord(
                generation: UUID(),
                serverURL: "https://sync.example.com",
                username: "legacy-user",
                deviceID: "phone",
                actionCursor: 42
            ))
        }
        context.insert(podcast)
        try context.save()
    }


    @MainActor
    private func assertRetainedState(
        _ store: LibraryStore,
        first: EpisodeID,
        second: EpisodeID,
        localFile: URL
    ) {
        XCTAssertEqual(store.snapshot.episodes.map(\.id), [first, second])
        XCTAssertEqual(store.snapshot.current, first)
        XCTAssertEqual(store.snapshot.position, 42)
        XCTAssertEqual(store.snapshot.queue, [second])
        XCTAssertEqual(store.episode(id: first)?.progress, 42)
        XCTAssertEqual(
            store.snapshot.downloads[first],
            DownloadMetadata(relativePath: "downloads/one.mp3", byteCount: 5)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: localFile.path))
    }

    private func persistedPodcastMetadata() throws -> (
        categories: [PodcastCategory], copyright: String?, websiteURL: URL?
    ) {
        let schema = Schema(versionedSchema: SchemaV5.self)
        let configuration = ModelConfiguration("Library", schema: schema, url: storeURL, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let record = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<StoredPodcastRecord>()).first)
        let categories = try record.categoriesData.map {
            try JSONDecoder().decode([PodcastCategory].self, from: $0)
        } ?? []
        return (categories, record.copyright, record.websiteURL.flatMap(URL.init(string:)))
    }

    private var storeURL: URL {
        directory.appendingPathComponent("library.store")
    }

    private var podcast: Podcast {
        Podcast(
            requestedURL: URL(string: "https://example.com/feed.xml")!,
            effectiveURL: URL(string: "https://example.com/redirect.xml")!,
            title: "Example",
            episodes: [
                Episode(
                    guid: "one",
                    title: "One",
                    enclosureURL: URL(string: "https://example.com/one.mp3")!,
                    duration: 60
                ),
                Episode(
                    guid: "two",
                    title: "Two",
                    enclosureURL: URL(string: "https://example.com/two.mp3")!,
                    duration: 60
                )
            ]
        )
    }
}

private enum IntegrationSaveFailure: Error {
    case requested
    case gateTimedOut
}

final class BoundedSaveGate: Sendable {
    private let state = Mutex((armed: false, blocked: false))
    private let entered = DispatchSemaphore(value: 0)
    private let unblocked = DispatchSemaphore(value: 0)

    var isBlocked: Bool { state.withLock { $0.blocked } }

    func arm() {
        state.withLock { $0.armed = true }
    }

    func intercept() throws {
        let shouldWait = state.withLock { value in
            guard value.armed else { return false }
            value.armed = false
            value.blocked = true
            return true
        }
        guard shouldWait else { return }
        entered.signal()
        defer { state.withLock { $0.blocked = false } }
        guard unblocked.wait(timeout: .now() + .seconds(5)) == .success else {
            throw IntegrationSaveFailure.gateTimedOut
        }
    }

    func waitUntilEntered() -> Bool {
        entered.wait(timeout: .now() + .seconds(5)) == .success
    }

    func release() {
        unblocked.signal()
    }
}

private enum IntegrationSubscriptionOperation: String, Codable {
    case follow
    case unfollow
}

private struct IntegrationSubscriptionIntent: Codable {
    let eventID: String
    let generation: Int
    let podcast: String
    let operation: IntegrationSubscriptionOperation
}

private struct IntegrationPendingAction: Codable {
    let eventID: String
    let generation: Int
    let action: GPodderEpisodeAction
}

private struct IntegrationLegacyState: Codable {
    var subscriptionCursor = 0
    var actionCursor = 0
    var lastSuccessfulSync: Date?
    var nextGeneration = 0
    var pendingSubscriptionIntents: [IntegrationSubscriptionIntent] = []
    var pendingEpisodeActions: [IntegrationPendingAction] = []
    var remoteInbox: String?
}

private struct IntegrationEpisodeJournalEntry: Codable {
    let eventID: String
    let journalGeneration: Int?
    let action: GPodderEpisodeAction
}

private final class IntegrationSecrets: GPodderSecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]

    func value(for key: String) throws -> String? {
        values[key]
    }

    func set(_ value: String, for key: String) throws {
        values[key] = value
    }

    func removeValue(for key: String) throws {
        values.removeValue(forKey: key)
    }
}
