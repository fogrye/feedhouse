import CryptoKit
import Foundation
import FeedHouseCore
import SQLite3
import SwiftData

struct LibraryBackupManifest: Codable, Equatable, Sendable {
    static let fileName = "Manifest.json"

    var schemaVersion: [Int]
    var appVersion: String
    var createdAt: Date
    var librarySHA256: String
    var statisticsSHA256: String?
    var settingsSHA256: String?
}

enum LibraryBackupError: LocalizedError, Equatable {
    case noBackup
    case unreadable
    case checksumMismatch
    case newerSchema
    case libraryNotOnDisk
    case snapshotFailed(String)

    var errorDescription: String? {
        switch self {
        case .noBackup: "No backup was found."
        case .unreadable: "The backup couldn't be read."
        case .checksumMismatch: "The backup is incomplete or damaged."
        case .newerSchema: "The backup was made by a newer version of FeedHouse. Update the app to restore it."
        case .libraryNotOnDisk: "The library isn't stored on disk."
        case let .snapshotFailed(message): "The library couldn't be copied: \(message)"
        }
    }
}

/// A backup is a folder holding a single-file copy of the SwiftData store, the listening
/// statistics, and a manifest with checksums. The live store never leaves Application Support.
enum LibraryBackup {
    static let libraryFileName = "Library.sqlite"
    static let statisticsFileName = ListeningStatistics.fileName
    static let settingsFileName = SyncedSettings.fileName
    static var currentSchemaVersion: [Int] {
        // The newest schema the migration plan can open; older backups migrate on open.
        let version = FeedHouseMigrationPlan.schemas.last!.versionIdentifier
        return [version.major, version.minor, version.patch]
    }

    /// `VACUUM INTO` reads one consistent transaction, so this is safe while SwiftData keeps the store open.
    static func snapshotDatabase(at storeURL: URL, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        var database: OpaquePointer?
        guard sqlite3_open_v2(storeURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(database)
            throw LibraryBackupError.snapshotFailed(message)
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 5_000)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "VACUUM INTO ?", -1, &statement, nil) == SQLITE_OK else {
            throw LibraryBackupError.snapshotFailed(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, destination.path, -1, transient)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw LibraryBackupError.snapshotFailed(String(cString: sqlite3_errmsg(database)))
        }
    }

    /// Builds a complete backup folder at `directory` (replacing anything there).
    @discardableResult
    static func write(
        storeURL: URL,
        statistics: Data?,
        settings: Data? = nil,
        appVersion: String,
        createdAt: Date,
        to directory: URL
    ) throws -> LibraryBackupManifest {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let libraryURL = directory.appendingPathComponent(libraryFileName)
        // Strip device-only data from a working copy, then vacuum again so deleted rows
        // don't linger in free pages of the file that leaves the device.
        let working = fileManager.temporaryDirectory.appendingPathComponent("BackupWorking-\(UUID().uuidString)")
        try fileManager.createDirectory(at: working, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: working) }
        let workingStore = working.appendingPathComponent(libraryFileName)
        try snapshotDatabase(at: storeURL, to: workingStore)
        try LibraryBackupSanitizer.sanitize(storeAt: workingStore)
        try snapshotDatabase(at: workingStore, to: libraryURL)
        if let statistics {
            try statistics.write(to: directory.appendingPathComponent(statisticsFileName), options: .atomic)
        }
        if let settings {
            try settings.write(to: directory.appendingPathComponent(settingsFileName), options: .atomic)
        }
        let manifest = LibraryBackupManifest(
            schemaVersion: currentSchemaVersion,
            appVersion: appVersion,
            createdAt: createdAt,
            librarySHA256: try sha256(of: libraryURL),
            statisticsSHA256: statistics.map(sha256),
            settingsSHA256: settings.map(sha256)
        )
        try encoder.encode(manifest).write(to: directory.appendingPathComponent(LibraryBackupManifest.fileName))
        return manifest
    }

    static func manifest(in directory: URL) throws -> LibraryBackupManifest {
        let url = directory.appendingPathComponent(LibraryBackupManifest.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryBackupError.noBackup }
        guard let data = try? Data(contentsOf: url),
              let manifest = try? decoder.decode(LibraryBackupManifest.self, from: data) else {
            throw LibraryBackupError.unreadable
        }
        return manifest
    }

    /// Checks that the folder is complete, undamaged, and readable by this app version.
    @discardableResult
    static func validate(_ directory: URL) throws -> LibraryBackupManifest {
        let manifest = try manifest(in: directory)
        guard manifest.schemaVersion.lexicographicallyPrecedes(currentSchemaVersion)
            || manifest.schemaVersion == currentSchemaVersion else {
            throw LibraryBackupError.newerSchema
        }
        let libraryURL = directory.appendingPathComponent(libraryFileName)
        guard (try? sha256(of: libraryURL)) == manifest.librarySHA256 else {
            throw LibraryBackupError.checksumMismatch
        }
        for (expected, name) in [
            (manifest.statisticsSHA256, statisticsFileName), (manifest.settingsSHA256, settingsFileName),
        ] {
            guard let expected else { continue }
            let url = directory.appendingPathComponent(name)
            guard (try? sha256(of: url)) == expected else { throw LibraryBackupError.checksumMismatch }
        }
        return manifest
    }

    static func sha256(of url: URL) throws -> String {
        sha256(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).hex
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// A validated backup copied next to the live store, applied at the next launch before the store opens.
struct LibraryRestoreStaging: Sendable {
    let pendingDirectory: URL
    let rollbackDirectory: URL
    let storeURL: URL
    let statisticsURL: URL

    static func standard(storeURL: URL, statisticsURL: URL) -> LibraryRestoreStaging {
        let base = storeURL.deletingLastPathComponent()
        return LibraryRestoreStaging(
            pendingDirectory: base.appendingPathComponent("PendingRestore", isDirectory: true),
            rollbackDirectory: base.appendingPathComponent("RestoreRollback", isDirectory: true),
            storeURL: storeURL,
            statisticsURL: statisticsURL
        )
    }

    var hasPendingRestore: Bool {
        FileManager.default.fileExists(
            atPath: pendingDirectory.appendingPathComponent(LibraryBackupManifest.fileName).path
        )
    }

    func stage(from backup: URL) throws {
        try LibraryBackup.validate(backup)
        let fileManager = FileManager.default
        let staging = pendingDirectory.deletingLastPathComponent()
            .appendingPathComponent("PendingRestore-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.removeItem(at: staging)
        try fileManager.copyItem(at: backup, to: staging)
        try LibraryBackup.validate(staging)
        try? fileManager.removeItem(at: pendingDirectory)
        try fileManager.moveItem(at: staging, to: pendingDirectory)
    }

    func cancel() {
        try? FileManager.default.removeItem(at: pendingDirectory)
    }

    /// Swaps the staged files in, keeping the replaced ones until `commit()`.
    /// Returns false when nothing was staged or the staged backup is no longer valid.
    func apply() throws -> Bool {
        let fileManager = FileManager.default
        // A previous attempt never reached commit (the app was killed while opening the restored
        // library): its rollback copy is the real library. Treat that restore as failed.
        if fileManager.fileExists(atPath: rollbackDirectory.path) {
            rollback()
            return false
        }
        guard hasPendingRestore else { return false }
        do {
            try LibraryBackup.validate(pendingDirectory)
        } catch {
            cancel()
            return false
        }
        do {
            try fileManager.createDirectory(at: rollbackDirectory, withIntermediateDirectories: true)
            for url in liveFiles where fileManager.fileExists(atPath: url.path) {
                try fileManager.moveItem(at: url, to: rollbackDirectory.appendingPathComponent(url.lastPathComponent))
            }
            // From here on, live files without a saved copy came from the backup, not the user.
            try Data().write(to: rollbackDirectory.appendingPathComponent(Self.swappedMarker))
            try fileManager.copyItem(
                at: pendingDirectory.appendingPathComponent(LibraryBackup.libraryFileName), to: storeURL
            )
            let statistics = pendingDirectory.appendingPathComponent(LibraryBackup.statisticsFileName)
            if fileManager.fileExists(atPath: statistics.path) {
                try fileManager.copyItem(at: statistics, to: statisticsURL)
            }
        } catch {
            rollback()
            throw error
        }
        return true
    }

    /// The settings in the staged backup, read after `apply()` and before `commit()`.
    var stagedSettings: Data? {
        try? Data(contentsOf: pendingDirectory.appendingPathComponent(LibraryBackup.settingsFileName))
    }

    /// Downloads recorded in the library that `apply()` replaced, read before `commit()`.
    func replacedDownloads() -> [EpisodeID: LibraryBackupSanitizer.Download] {
        let replaced = rollbackDirectory.appendingPathComponent(storeURL.lastPathComponent)
        guard FileManager.default.fileExists(atPath: replaced.path) else { return [:] }
        return (try? LibraryBackupSanitizer.downloads(inStoreAt: replaced)) ?? [:]
    }

    /// The restored store opened: drop the replaced files and the staged copy.
    func commit() {
        try? FileManager.default.removeItem(at: rollbackDirectory)
        cancel()
    }

    /// The restored store couldn't open: put the replaced files back and forget the staged copy.
    func rollback() {
        restoreRolledBackFiles()
        cancel()
    }

    private static let swappedMarker = ".swapped"

    /// Puts every saved file back; the rollback folder is removed only once nothing is left in it.
    private func restoreRolledBackFiles() {
        let fileManager = FileManager.default
        let marker = rollbackDirectory.appendingPathComponent(Self.swappedMarker)
        let swapped = fileManager.fileExists(atPath: marker.path)
        for url in liveFiles {
            let saved = rollbackDirectory.appendingPathComponent(url.lastPathComponent)
            if fileManager.fileExists(atPath: saved.path) {
                try? fileManager.removeItem(at: url)
                try? fileManager.moveItem(at: saved, to: url)
            } else if swapped {
                try? fileManager.removeItem(at: url)
            }
        }
        try? fileManager.removeItem(at: marker)
        let remaining = (try? fileManager.contentsOfDirectory(atPath: rollbackDirectory.path)) ?? []
        if remaining.isEmpty { try? fileManager.removeItem(at: rollbackDirectory) }
    }

    /// The sessions file goes with the statistics file: a restored backup carries its sessions inside the
    /// statistics file, and a leftover device file would otherwise win over them.
    private var liveFiles: [URL] {
        let path = storeURL.path
        return [
            storeURL, URL(fileURLWithPath: path + "-wal"), URL(fileURLWithPath: path + "-shm"), statisticsURL,
            ListeningStatistics.sessionsURL(besides: statisticsURL),
        ]
    }
}
