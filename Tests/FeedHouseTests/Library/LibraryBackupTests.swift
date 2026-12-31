import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore
import SwiftData

@MainActor
final class LibraryBackupTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = try makeTemporaryDirectory()
    }

    func testBackupRestoresLibraryAndStatisticsOnAnotherDevice() async throws {
        let (source, episode) = try await makeLibrary(in: "source")
        try await source.setPlayed(episode, isPlayed: true)
        var uptime: TimeInterval = 0
        let statistics = ListeningStatistics(fileURL: root.appendingPathComponent("source/stats.json"), clock: { uptime })
        statistics.begin(feedID: episode.feedID, position: 0)
        statistics.observe(position: 0, playing: true, rate: 1)
        uptime += 42
        statistics.observe(position: 42, playing: true, rate: 1)

        let container = root.appendingPathComponent("iCloud")
        let backup = try makeService(library: source, statistics: statistics, container: container, staging: nil)
        await backup.refresh()
        XCTAssertEqual(backup.availability, .available)
        XCTAssertNil(backup.lastBackupAt)
        await backup.setEnabled(true)
        XCTAssertNil(backup.errorMessage)
        XCTAssertNotNil(backup.lastBackupAt)

        let targetDirectory = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let staging = LibraryRestoreStaging.standard(
            storeURL: targetDirectory.appendingPathComponent("Library.store"),
            statisticsURL: targetDirectory.appendingPathComponent("stats.json")
        )
        let target = try makeService(
            library: try await LibraryStore.open(inMemory: true), statistics: ListeningStatistics(),
            container: container, staging: staging
        )
        await target.restoreFromBackup()
        XCTAssertNil(target.errorMessage)
        XCTAssertTrue(target.isRestoreStaged)

        XCTAssertTrue(try staging.apply())
        let restored = try await LibraryStore.open(storeURL: staging.storeURL)
        staging.commit()
        XCTAssertFalse(staging.hasPendingRestore)
        XCTAssertEqual(restored.snapshot.podcasts.map(\.title), ["Backup Podcast"])
        XCTAssertEqual(restored.episode(id: episode)?.isPlayed, true)
        XCTAssertEqual(ListeningStatistics(fileURL: staging.statisticsURL).secondsListened(to: episode.feedID), 42)
    }

    func testEnablingBackupWithAnEmptyLibraryKeepsTheExistingBackup() async throws {
        let (source, _) = try await makeLibrary(in: "source")
        let container = root.appendingPathComponent("iCloud")
        let original = try makeService(library: source, statistics: ListeningStatistics(), container: container, staging: nil)
        await original.setEnabled(true)
        let firstBackup = try XCTUnwrap(original.lastBackupAt)

        let directory = root.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fresh = try await LibraryStore.open(storeURL: directory.appendingPathComponent("Library.store"))
        let reinstalled = try makeService(library: fresh, statistics: ListeningStatistics(), container: container, staging: nil)
        await reinstalled.setEnabled(true)
        XCTAssertNotNil(reinstalled.errorMessage)

        let manifest = try LibraryBackup.manifest(in: container.appendingPathComponent(ICloudBackupService.backupFolderName))
        XCTAssertEqual(manifest.createdAt.timeIntervalSince1970, firstBackup.timeIntervalSince1970, accuracy: 1)
    }

    func testRestoredBackupSessionsReplaceThisDevicesSessionsFile() async throws {
        let (library, _) = try await makeLibrary(in: "source")
        let start = Date(timeIntervalSince1970: 1_000)
        func session(_ feed: String) -> ListeningStatistics.Session {
            ListeningStatistics.Session(
                start: start, end: start.addingTimeInterval(120), feedID: feed, groupID: nil, seconds: 120
            )
        }
        let backedUp = ListeningStatistics.Counters(sessions: [session("backup")])
        let backup = root.appendingPathComponent("backup")
        try LibraryBackup.write(
            storeURL: try XCTUnwrap(library.storeURL), statistics: try JSONEncoder().encode(backedUp),
            appVersion: "1", createdAt: Date(), to: backup
        )

        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let staging = LibraryRestoreStaging.standard(
            storeURL: target.appendingPathComponent("Library.store"),
            statisticsURL: target.appendingPathComponent(ListeningStatistics.fileName)
        )
        try Data("original".utf8).write(to: staging.storeURL)
        let deviceSessions = ListeningStatistics.sessionsURL(besides: staging.statisticsURL)
        try JSONEncoder().encode(ListeningStatistics.Counters(sessions: [session("device")]))
            .write(to: staging.statisticsURL)
        try Data(#"{"sessions":[],"completions":[]}"#.utf8).write(to: deviceSessions)
        try staging.stage(from: backup)

        XCTAssertTrue(try staging.apply())
        XCTAssertFalse(FileManager.default.fileExists(atPath: deviceSessions.path))
        staging.commit()

        let restored = ListeningStatistics(fileURL: staging.statisticsURL)
        XCTAssertEqual(restored.counters.sessions.map(\.feedID), ["backup"])
        // The restored sessions are written to the sessions file, so the next bucket-only flush keeps them.
        XCTAssertTrue(FileManager.default.fileExists(atPath: deviceSessions.path))
    }

    func testRejectsDamagedAndNewerBackups() async throws {
        let (library, _) = try await makeLibrary(in: "source")
        let storeURL = try XCTUnwrap(library.storeURL)
        let backup = root.appendingPathComponent("backup")
        let staging = LibraryRestoreStaging.standard(
            storeURL: root.appendingPathComponent("target/Library.store"),
            statisticsURL: root.appendingPathComponent("target/stats.json")
        )

        try LibraryBackup.write(storeURL: storeURL, statistics: Data("{}".utf8), appVersion: "1", createdAt: Date(), to: backup)
        try Data("tampered".utf8).write(to: backup.appendingPathComponent(LibraryBackup.statisticsFileName))
        XCTAssertThrowsError(try staging.stage(from: backup)) {
            XCTAssertEqual($0 as? LibraryBackupError, .checksumMismatch)
        }

        let manifest = try LibraryBackup.write(
            storeURL: storeURL, statistics: nil, appVersion: "1", createdAt: Date(), to: backup
        )
        var newer = manifest
        newer.schemaVersion = [LibraryBackup.currentSchemaVersion[0] + 1, 0, 0]
        try JSONEncoder.iso8601.encode(newer).write(to: backup.appendingPathComponent(LibraryBackupManifest.fileName))
        XCTAssertThrowsError(try staging.stage(from: backup)) {
            XCTAssertEqual($0 as? LibraryBackupError, .newerSchema)
        }
        XCTAssertFalse(staging.hasPendingRestore)
        XCTAssertFalse(try staging.apply())
    }

    func testRollbackPutsReplacedLibraryBack() async throws {
        let (library, _) = try await makeLibrary(in: "source")
        let backup = root.appendingPathComponent("backup")
        try LibraryBackup.write(
            storeURL: try XCTUnwrap(library.storeURL), statistics: nil, appVersion: "1", createdAt: Date(), to: backup
        )
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let staging = LibraryRestoreStaging.standard(
            storeURL: target.appendingPathComponent("Library.store"),
            statisticsURL: target.appendingPathComponent("stats.json")
        )
        try Data("original".utf8).write(to: staging.storeURL)
        try staging.stage(from: backup)

        XCTAssertTrue(try staging.apply())
        XCTAssertNotEqual(try Data(contentsOf: staging.storeURL), Data("original".utf8))
        staging.rollback()
        XCTAssertEqual(try Data(contentsOf: staging.storeURL), Data("original".utf8))
        XCTAssertFalse(staging.hasPendingRestore)
    }

    func testInterruptedRestoreRecoversOriginalLibraryOnNextLaunch() async throws {
        let (library, _) = try await makeLibrary(in: "source")
        let backup = root.appendingPathComponent("backup")
        try LibraryBackup.write(
            storeURL: try XCTUnwrap(library.storeURL), statistics: nil, appVersion: "1", createdAt: Date(), to: backup
        )
        let target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let staging = LibraryRestoreStaging.standard(
            storeURL: target.appendingPathComponent("Library.store"),
            statisticsURL: target.appendingPathComponent("stats.json")
        )
        try Data("original".utf8).write(to: staging.storeURL)
        try Data("original-wal".utf8).write(to: URL(fileURLWithPath: staging.storeURL.path + "-wal"))
        try staging.stage(from: backup)
        XCTAssertTrue(try staging.apply())
        // Opening the restored library creates files the original never had.
        try Data("restored-shm".utf8).write(to: URL(fileURLWithPath: staging.storeURL.path + "-shm"))

        // Killed before commit: the next launch must bring the original back and not retry.
        XCTAssertFalse(try staging.apply())
        XCTAssertEqual(try Data(contentsOf: staging.storeURL), Data("original".utf8))
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: staging.storeURL.path + "-wal")), Data("original-wal".utf8)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.storeURL.path + "-shm"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.rollbackDirectory.path))
        XCTAssertFalse(staging.hasPendingRestore)
    }

    func testBackupLeavesDeviceOnlyDataBehindAndKeepsTheSession() async throws {
        let (library, episode) = try await makeLibrary(in: "source")
        let storeURL = try XCTUnwrap(library.storeURL)
        try await library.recordDownload(episodeID: episode, relativePath: "files/a.mp3", byteCount: 42)
        try await library.enqueuePlaybackMetadata(PlaybackSessionMetadata(
            queue: [episode], rate: 1.5, sleepDeadline: Date().addingTimeInterval(600), sleepEndEpisode: nil
        )).value
        await library.flushPersistence()
        // A gPodder account written the way the sync service stores it.
        let schema = Schema(versionedSchema: SchemaV15.self)
        let container = try ModelContainer(
            for: schema, migrationPlan: FeedHouseMigrationPlan.self,
            configurations: [ModelConfiguration("Seed", schema: schema, url: storeURL, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        context.insert(SchemaV6.StoredSyncAccountRecord(
            generation: UUID(), serverURL: "https://sync.example", username: "alice", deviceID: "iphone"
        ))
        try context.save()

        let backup = root.appendingPathComponent("backup")
        let settings = try SyncedSettings.encoded(from: try makeDefaults([PlaybackPreferences.defaultRateKey: 1.25]))
        try LibraryBackup.write(
            storeURL: storeURL, statistics: nil, settings: settings, appVersion: "1", createdAt: Date(), to: backup
        )
        let copy = root.appendingPathComponent("inspect/Library.store")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: backup.appendingPathComponent(LibraryBackup.libraryFileName), to: copy)
        let restored = try await LibraryStore.open(storeURL: copy)

        let account = try await restored.syncAccount()
        XCTAssertNil(account)
        XCTAssertTrue(restored.snapshot.downloads.isEmpty)
        XCTAssertNil(restored.snapshot.sleepDeadline)
        XCTAssertEqual(restored.snapshot.queue, [episode])
        XCTAssertEqual(restored.snapshot.rate, 1.5)
        let raw = try Data(contentsOf: backup.appendingPathComponent(LibraryBackup.libraryFileName))
        XCTAssertNil(raw.range(of: Data("sync.example".utf8)), "Deleted rows must not linger in free pages")
    }

    func testBackupHoldsNoProxyToken() async throws {
        let storeURL = root.appendingPathComponent("proxied/Library.store")
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let library = try await LibraryStore.open(storeURL: storeURL)
        let base = "https://proxy.example/u/s3cret-token"
        // https://a.example/f.xml and https://y.example/v
        let feed = URL(string: "\(base)/feed/aHR0cHM6Ly9hLmV4YW1wbGUvZi54bWw.xml")!
        let followed = try await library.follow(Podcast(
            requestedURL: feed, effectiveURL: feed, title: "Show",
            episodes: [Episode(guid: "a", title: "A", enclosureURL: URL(string: "\(base)/audio/aHR0cHM6Ly95LmV4YW1wbGUvdg.m4a")!,
                               duration: 100, transcripts: [TranscriptLink(
                                url: URL(string: "\(base)/r/1/transcript.json")!, mimeType: "application/json")])]
        ))
        let id = EpisodeID(feedID: try XCTUnwrap(followed.newFeedID), guid: "a")
        _ = try await library.applyProxyArtifacts([ProxyEpisodeArtifacts(
            feed: feed.absoluteString, guid: "a", chapters: "\(base)/r/1/chapters.json",
            segments: "\(base)/r/1/segments.json", timeline: "file", size: 9
        )])
        let guid = library.podcasts.first?.podcastGUID
        await library.flushPersistence()

        let backup = root.appendingPathComponent("backup")
        try LibraryBackup.write(storeURL: storeURL, statistics: nil, appVersion: "1", createdAt: Date(), to: backup)

        let file = backup.appendingPathComponent(LibraryBackup.libraryFileName)
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("s3cret-token".utf8)))
        let copy = root.appendingPathComponent("inspect/Library.store")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: copy)
        let restored = try await LibraryStore.open(storeURL: copy)
        XCTAssertEqual(restored.podcasts.first?.effectiveURL.absoluteString, "https://a.example/f.xml")
        XCTAssertEqual(restored.podcasts.first?.podcastGUID, guid)
        let episode = try XCTUnwrap(restored.episode(id: id))
        XCTAssertEqual(episode.enclosureURL.absoluteString, "https://y.example/v")
        XCTAssertNil(episode.chaptersURL)
        XCTAssertNil(episode.segmentsURL)
        XCTAssertNil(episode.fileTimelineSize)
    }

    func testRestoreKeepsThisDevicesDownloadsAndAppliesOnlySyncedSettings() async throws {
        let (source, episode) = try await makeLibrary(in: "source")
        let backup = root.appendingPathComponent("backup")
        let foreign = [PlaybackPreferences.defaultRateKey: 1.25, ICloudBackupService.enabledKey: true] as [String: Any]
        let settings = try PropertyListSerialization.data(fromPropertyList: foreign, format: .binary, options: 0)
        try LibraryBackup.write(
            storeURL: try XCTUnwrap(source.storeURL), statistics: nil, settings: settings,
            appVersion: "1", createdAt: Date(), to: backup
        )

        // The same iPhone the backup came from, which has since downloaded the episode.
        let targetDirectory = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let targetStore = targetDirectory.appendingPathComponent("Library.store")
        let prepared = root.appendingPathComponent("prepared/Library.store")
        try FileManager.default.createDirectory(at: prepared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: backup.appendingPathComponent(LibraryBackup.libraryFileName), to: prepared)
        try recordDownload(of: episode, path: "files/local.mp3", inStoreAt: prepared)
        // Nothing has the library open yet at launch, when a restore is applied.
        try LibraryBackup.snapshotDatabase(at: prepared, to: targetStore)
        let staging = LibraryRestoreStaging.standard(
            storeURL: targetStore,
            statisticsURL: root.appendingPathComponent("target/stats.json")
        )
        try staging.stage(from: backup)
        XCTAssertTrue(try staging.apply())
        let carried = staging.replacedDownloads()
        XCTAssertEqual(carried[episode]?.relativePath, "files/local.mp3")

        let defaults = try makeDefaults([:])
        SyncedSettings.apply(try XCTUnwrap(staging.stagedSettings), to: defaults)
        XCTAssertEqual(PlaybackPreferences.defaultRate(in: defaults), 1.25)
        XCTAssertNil(defaults.object(forKey: ICloudBackupService.enabledKey))
        // Committing drops the replaced library and the staged copy, so carried downloads must be read before.
        staging.commit()
        XCTAssertTrue(staging.replacedDownloads().isEmpty)
        XCTAssertNil(staging.stagedSettings)
        XCTAssertFalse(staging.hasPendingRestore)
    }

    private func recordDownload(of episode: EpisodeID, path: String, inStoreAt url: URL) throws {
        let schema = Schema(versionedSchema: SchemaV15.self)
        let container = try ModelContainer(
            for: schema, migrationPlan: FeedHouseMigrationPlan.self,
            configurations: [ModelConfiguration("Seed", schema: schema, url: url, cloudKitDatabase: .none)]
        )
        let context = ModelContext(container)
        let record = try XCTUnwrap(try context.fetch(FetchDescriptor<SchemaV14.StoredEpisodeRecord>())
            .first { $0.feedID == episode.feedID.rawValue && $0.guid == episode.guid })
        record.downloadRelativePath = path
        record.downloadByteCount = 7
        try context.save()
    }

    private func makeDefaults(_ values: [String: Any]) throws -> UserDefaults {
        let defaults = try makeIsolatedDefaults()
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    private func makeLibrary(in folder: String) async throws -> (LibraryStore, EpisodeID) {
        let directory = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try await LibraryStore.open(storeURL: directory.appendingPathComponent("Library.store"))
        let podcast = Podcast(
            requestedURL: URL(string: "https://example.com/backup.xml")!,
            effectiveURL: URL(string: "https://example.com/backup.xml")!,
            title: "Backup Podcast",
            episodes: [
                Episode(guid: "a", title: "A", enclosureURL: URL(string: "https://example.com/a.mp3")!, duration: 100)
            ]
        )
        let feedID = try await store.followNew(podcast)
        return (store, EpisodeID(feedID: feedID, guid: "a"))
    }

    private func makeService(
        library: LibraryStore, statistics: ListeningStatistics, container: URL, staging: LibraryRestoreStaging?
    ) throws -> ICloudBackupService {
        ICloudBackupService(
            library: library, statistics: statistics, staging: staging,
            defaults: try makeIsolatedDefaults(),
            containerURL: { container }
        )
    }
}

private extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
