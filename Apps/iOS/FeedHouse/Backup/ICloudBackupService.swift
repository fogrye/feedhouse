import Foundation
import Observation

/// The one switch for anything leaving the device. Off, the library, statistics and settings stay on this
/// iPhone. On, `SyncedSettings` follow the listener live through iCloud key-value storage, and a backup of the
/// library, statistics and those settings is copied into the app's iCloud container.
/// Restoring stages the backup; it replaces the library the next time FeedHouse launches.
@MainActor
@Observable
final class ICloudBackupService {
    enum Availability: Equatable {
        case checking
        case available
        case unavailable
    }

    nonisolated static let enabledKey = "iCloudBackup.enabled"
    nonisolated static let backupFolderName = "Backup"
    /// Automatic backups when leaving the app are skipped if the last one is newer than this.
    nonisolated static let automaticInterval: TimeInterval = 15 * 60

    private(set) var isEnabled: Bool
    private(set) var availability: Availability = .checking
    private(set) var lastBackupAt: Date?
    private(set) var isBusy = false
    private(set) var errorMessage: String?
    private(set) var isRestoreStaged: Bool

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let statistics: ListeningStatistics
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let staging: LibraryRestoreStaging?
    @ObservationIgnored private let settingsSync: CloudSettingsSync?
    @ObservationIgnored private let containerURL: @Sendable () -> URL?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let appVersion: String

    init(
        library: LibraryStore,
        statistics: ListeningStatistics,
        staging: LibraryRestoreStaging?,
        settingsSync: CloudSettingsSync? = nil,
        defaults: UserDefaults = .standard,
        containerURL: @escaping @Sendable () -> URL? = {
            FileManager.default.url(forUbiquityContainerIdentifier: nil)
        },
        now: @escaping () -> Date = Date.init,
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    ) {
        self.library = library
        self.statistics = statistics
        self.staging = staging
        self.settingsSync = settingsSync
        self.defaults = defaults
        self.containerURL = containerURL
        self.now = now
        self.appVersion = appVersion
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        isRestoreStaged = staging?.hasPendingRestore ?? false
        if isEnabled { settingsSync?.start() }
    }

    var statusDescription: String {
        if isBusy { return "Backing up…" }
        switch availability {
        case .checking: return "Checking iCloud…"
        case .unavailable: return "Sign in to iCloud to back up"
        case .available:
            guard isEnabled else { return "Not backing up" }
            guard let lastBackupAt else { return "No backup yet" }
            return "Last backup: \(lastBackupAt.formatted(.relative(presentation: .named)))"
        }
    }

    /// Resolves the iCloud container (never on the main thread) and reads the latest backup date.
    func refresh() async {
        let backupURL = await backupDirectory()
        guard let backupURL else {
            availability = .unavailable
            return
        }
        availability = .available
        lastBackupAt = await Task.detached {
            try? Self.coordinatedManifest(in: backupURL).createdAt
        }.value
    }

    func setEnabled(_ enabled: Bool) async {
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        errorMessage = nil
        if enabled {
            settingsSync?.start()
            await backUpNow()
        } else {
            settingsSync?.stop()
        }
    }

    func backUpIfDue() async {
        guard isEnabled else { return }
        if let lastBackupAt, now().timeIntervalSince(lastBackupAt) < Self.automaticInterval { return }
        await backUpNow()
    }

    func backUpNow() async {
        guard isEnabled, !isBusy else { return }
        guard let storeURL = library.storeURL else {
            errorMessage = LibraryBackupError.libraryNotOnDisk.localizedDescription
            return
        }
        isBusy = true
        defer { isBusy = false }
        guard let backupURL = await backupDirectory() else {
            availability = .unavailable
            return
        }
        availability = .available
        // A fresh install has an empty library; turning Backup on must not replace the backup it should restore.
        if library.podcasts.isEmpty,
           (try? await Task.detached { try Self.coordinatedManifest(in: backupURL) }.value) != nil {
            errorMessage = "An iCloud backup already exists. Restore it, or subscribe to a podcast before backing up."
            return
        }
        await library.flushPersistence()
        statistics.flush()
        let statisticsData = try? JSONEncoder().encode(statistics.counters)
        let settingsData = try? SyncedSettings.encoded(from: defaults)
        let createdAt = now()
        let appVersion = appVersion
        do {
            let manifest = try await Task.detached {
                try Self.writeBackup(
                    storeURL: storeURL, statistics: statisticsData, settings: settingsData,
                    appVersion: appVersion, createdAt: createdAt, to: backupURL
                )
            }.value
            lastBackupAt = manifest.createdAt
            errorMessage = nil
        } catch {
            errorMessage = "Backup failed: \(error.localizedDescription)"
        }
    }

    /// Downloads and validates the iCloud backup, then stages it for the next launch.
    func restoreFromBackup() async {
        guard !isBusy, let staging else { return }
        isBusy = true
        defer { isBusy = false }
        guard let backupURL = await backupDirectory() else {
            availability = .unavailable
            return
        }
        do {
            try await Task.detached {
                try await Self.download(backupURL)
                try Self.coordinatedRead(of: backupURL) { try staging.stage(from: $0) }
            }.value
            isRestoreStaged = true
            errorMessage = nil
        } catch {
            errorMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    func cancelRestore() {
        staging?.cancel()
        isRestoreStaged = false
    }

    private func backupDirectory() async -> URL? {
        let containerURL = containerURL
        return await Task.detached {
            containerURL()?.appendingPathComponent(Self.backupFolderName, isDirectory: true)
        }.value
    }

    // MARK: - File coordination (off the main actor)

    nonisolated private static func writeBackup(
        storeURL: URL, statistics: Data?, settings: Data?, appVersion: String, createdAt: Date, to destination: URL
    ) throws -> LibraryBackupManifest {
        let fileManager = FileManager.default
        let local = fileManager.temporaryDirectory.appendingPathComponent("Backup-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: local) }
        let manifest = try LibraryBackup.write(
            storeURL: storeURL, statistics: statistics, settings: settings,
            appVersion: appVersion, createdAt: createdAt, to: local
        )
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(
            writingItemAt: destination, options: .forReplacing, error: &coordinationError
        ) { url in
            do {
                if fileManager.fileExists(atPath: url.path) {
                    _ = try fileManager.replaceItemAt(url, withItemAt: local)
                } else {
                    try fileManager.moveItem(at: local, to: url)
                }
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError { throw error }
        return manifest
    }

    nonisolated private static func coordinatedRead(of url: URL, _ read: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var readError: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            do { try read(url) } catch { readError = error }
        }
        if let error = coordinationError ?? readError { throw error }
    }

    nonisolated private static func coordinatedManifest(in url: URL) throws -> LibraryBackupManifest {
        try download([url.appendingPathComponent(LibraryBackupManifest.fileName)])
        var manifest: LibraryBackupManifest?
        try coordinatedRead(of: url) { manifest = try LibraryBackup.manifest(in: $0) }
        guard let manifest else { throw LibraryBackupError.noBackup }
        return manifest
    }

    nonisolated private static func download(_ backupURL: URL) async throws {
        let names = [
            LibraryBackupManifest.fileName, LibraryBackup.libraryFileName,
            LibraryBackup.statisticsFileName, LibraryBackup.settingsFileName,
        ]
        let files = names.map { backupURL.appendingPathComponent($0) }
        let deadline = Date().addingTimeInterval(120)
        while true {
            let pending = try download(files)
            if pending.isEmpty { return }
            guard Date() < deadline else { throw LibraryBackupError.unreadable }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// Asks iCloud for any placeholder files and returns those still not downloaded.
    @discardableResult
    nonisolated private static func download(_ files: [URL]) throws -> [URL] {
        let fileManager = FileManager.default
        var pending: [URL] = []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
            ]), values.isUbiquitousItem == true else {
                // Not an iCloud item: either a plain local file or absent.
                if file.lastPathComponent == LibraryBackupManifest.fileName,
                   !fileManager.fileExists(atPath: file.path) {
                    throw LibraryBackupError.noBackup
                }
                continue
            }
            if values.ubiquitousItemDownloadingStatus != .current {
                try fileManager.startDownloadingUbiquitousItem(at: file)
                pending.append(file)
            }
        }
        return pending
    }
}
