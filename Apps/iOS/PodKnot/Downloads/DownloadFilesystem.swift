import Foundation
import PodKnotCore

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

    func stage(_ location: URL) throws -> URL {
        let staged = stagingDirectory.appendingPathComponent(UUID().uuidString.lowercased()).appendingPathExtension("part")
        try FileManager.default.moveItem(at: location, to: staged)
        return staged
    }

    func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    func commit(_ stagedURL: URL, fileExtension: String) throws -> (relativePath: String, url: URL, byteCount: Int64) {
        let byteCount = fileSize(at: stagedURL)
        let relativePath = "files/\(UUID().uuidString.lowercased()).\(fileExtension)"
        guard let url = fileURL(for: relativePath) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.moveItem(at: stagedURL, to: url)
        return (relativePath, url, byteCount)
    }

    func stageRemoval(of url: URL) throws -> URL {
        let staged = removalDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("removing")
        try FileManager.default.moveItem(at: url, to: staged)
        return staged
    }

    func rollbackRemoval(from staged: URL, to original: URL) {
        // Keep the mapping unchanged when restoration fails; a missing file is not playable.
        try? FileManager.default.moveItem(at: staged, to: original)
    }

    func remove(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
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
            ))?.filter { !referenced.contains($0.standardizedFileURL) && isRegularFile(at: $0) } ?? []
        }.sorted { $0.path < $1.path }
    }

    func reconcile(downloads: [EpisodeID: DownloadMetadata]) -> DownloadReconciliation {
        var items: [EpisodeID: DownloadSnapshot] = [:]
        for (episodeID, metadata) in downloads {
            let url = fileURL(for: metadata.relativePath)
            let validURL = url.flatMap { isRegularFile(at: $0) ? $0 : nil }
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
