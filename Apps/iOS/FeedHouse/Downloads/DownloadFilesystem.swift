import Foundation
import FeedHouseCore

struct DownloadReconciliation: Sendable {
    let items: [EpisodeID: DownloadSnapshot]
    let storageSummary: StorageSummary
    let unreferencedFiles: [URL]
}

// Filesystem operations are independent of the observable service's actor isolation.
struct DownloadFilesystem: Sendable {
    let rootDirectory: URL
    let freeBytesProvider: @Sendable () -> Int64

    var filesDirectory: URL { rootDirectory.appendingPathComponent("files", isDirectory: true) }
    var stagingDirectory: URL { rootDirectory.appendingPathComponent("staging", isDirectory: true) }
    var removalDirectory: URL { rootDirectory.appendingPathComponent("removing", isDirectory: true) }

    init(rootDirectory: URL, freeBytesProvider: @escaping @Sendable () -> Int64) throws {
        self.rootDirectory = rootDirectory
        self.freeBytesProvider = freeBytesProvider
        for directory in [filesDirectory, stagingDirectory, removalDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for directory in [rootDirectory, filesDirectory, stagingDirectory, removalDirectory] {
            Self.excludeFromBackup(directory)
        }
    }

    /// Episode audio can be downloaded again, so it stays out of iCloud and computer backups. The directories and
    /// each committed file are marked, which also covers files saved before the flag existed.
    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func isExcludedFromBackup(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
    }

    func fileURL(for relativePath: String) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains(".."),
              relativePath.split(separator: "/").first == "files"
        else { return nil }
        let url = rootDirectory.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(rootDirectory.standardizedFileURL.path + "/") else { return nil }
        return url
    }

    func isRegularFile(at url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// When the file was committed: commits move a fresh download into place, so its creation date is the download date.
    func creationDate(for relativePath: String) -> Date? {
        guard let url = fileURL(for: relativePath) else { return nil }
        return try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    func stage(_ location: URL) throws -> URL {
        let staged = stagingDirectory.appendingPathComponent(UUID().uuidString.lowercased()).appendingPathExtension("part")
        try FileManager.default.moveItem(at: location, to: staged)
        return staged
    }

    /// Removes the file and its Megaphone ad map, if it has one.
    func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: Self.adMapURL(forFileAt: url))
    }

    // MARK: Megaphone ad map sidecar

    static let adMapSuffix = ".admap.json"

    /// Where the ad map of the session saved at `url` lives: next to it, so it is staged, restored and removed with it.
    static func adMapURL(forFileAt url: URL) -> URL {
        URL(fileURLWithPath: url.path + adMapSuffix)
    }

    /// The ad map saved with the download at `url`; nil for a download without one, or an unreadable one.
    static func adMap(forFileAt url: URL) -> MegaphoneAdMap? {
        guard let data = try? Data(contentsOf: adMapURL(forFileAt: url)) else { return nil }
        return try? JSONDecoder().decode(MegaphoneAdMap.self, from: data)
    }

    func writeAdMap(_ map: MegaphoneAdMap, forFileAt url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let sidecar = Self.adMapURL(forFileAt: url)
        try encoder.encode(map).write(to: sidecar, options: .atomic)
        Self.excludeFromBackup(sidecar)
    }

    func commit(_ stagedURL: URL, fileExtension: String) throws -> (relativePath: String, url: URL, byteCount: Int64) {
        let byteCount = fileSize(at: stagedURL)
        let relativePath = "files/\(UUID().uuidString.lowercased()).\(fileExtension)"
        guard let url = fileURL(for: relativePath) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.moveItem(at: stagedURL, to: url)
        Self.excludeFromBackup(url)
        return (relativePath, url, byteCount)
    }

    func stageRemoval(of url: URL) throws -> URL {
        let staged = removalDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("removing")
        let sidecar = Self.adMapURL(forFileAt: url)
        let hasSidecar = FileManager.default.fileExists(atPath: sidecar.path)
        if hasSidecar {
            try FileManager.default.moveItem(at: sidecar, to: Self.adMapURL(forFileAt: staged))
        }
        do {
            try FileManager.default.moveItem(at: url, to: staged)
        } catch {
            if hasSidecar { try? FileManager.default.moveItem(at: Self.adMapURL(forFileAt: staged), to: sidecar) }
            throw error
        }
        return staged
    }

    func rollbackRemoval(from staged: URL, to original: URL) {
        // Keep the mapping unchanged when restoration fails; a missing file is not playable.
        try? FileManager.default.moveItem(at: staged, to: original)
        let stagedSidecar = Self.adMapURL(forFileAt: staged)
        if FileManager.default.fileExists(atPath: stagedSidecar.path) {
            try? FileManager.default.moveItem(at: stagedSidecar, to: Self.adMapURL(forFileAt: original))
        }
    }

    func remove(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
        let sidecar = Self.adMapURL(forFileAt: url)
        if FileManager.default.fileExists(atPath: sidecar.path) {
            try FileManager.default.removeItem(at: sidecar)
        }
    }

    func downloadedBytes(_ downloads: [EpisodeID: DownloadMetadata]) -> Int64 {
        downloads.values.reduce(into: Int64(0)) { total, metadata in
            if let url = fileURL(for: metadata.relativePath), isRegularFile(at: url) {
                total += metadata.byteCount
            }
        }
    }

    func unreferencedFiles(_ downloads: [EpisodeID: DownloadMetadata]) -> [URL] {
        let referenced = Set(downloads.values.compactMap { fileURL(for: $0.relativePath)?.standardizedFileURL })
        return [filesDirectory, stagingDirectory, removalDirectory].flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
            ))?.filter { !referenced.contains($0.standardizedFileURL) && isRegularFile(at: $0) && !isAdMapOfExistingFile($0) }
                ?? []
        }.sorted { $0.path < $1.path }
    }

    /// A sidecar belongs to the file it sits next to and is listed, removed and kept with it.
    private func isAdMapOfExistingFile(_ url: URL) -> Bool {
        guard url.lastPathComponent.hasSuffix(Self.adMapSuffix) else { return false }
        return FileManager.default.fileExists(atPath: String(url.path.dropLast(Self.adMapSuffix.count)))
    }

    func reconcile(downloads: [EpisodeID: DownloadMetadata]) -> DownloadReconciliation {
        var items: [EpisodeID: DownloadSnapshot] = [:]
        for (episodeID, metadata) in downloads {
            let url = fileURL(for: metadata.relativePath)
            let validURL = url.flatMap { isRegularFile(at: $0) ? $0 : nil }
            if let validURL, !isExcludedFromBackup(validURL) { Self.excludeFromBackup(validURL) }
            items[episodeID] = DownloadSnapshot(
                episodeID: episodeID,
                state: validURL == nil ? .failed(.missingFile) : .downloaded(relativePath: metadata.relativePath),
                bytesWritten: metadata.byteCount,
                bytesExpected: metadata.byteCount,
                localURL: validURL
            )
        }
        return DownloadReconciliation(
            items: items,
            storageSummary: StorageSummary(downloadedBytes: downloadedBytes(downloads), freeBytes: freeBytesProvider()),
            unreferencedFiles: unreferencedFiles(downloads)
        )
    }
}
