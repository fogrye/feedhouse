import CryptoKit
import Foundation
import PodKnotCore

struct TranscriptDocument: Codable, Equatable, Sendable {
    enum Source: Codable, Equatable, Sendable {
        case publisher(URL)
        case onDevice(engine: String)
    }

    let source: Source
    /// The spoken language, when the publisher declared it or the engine detected it.
    let language: String?
    let segments: [TranscriptSegment]
    let createdAt: Date

    var isOnDevice: Bool {
        if case .onDevice = source { true } else { false }
    }
}

/// Transcripts saved as one JSON file per episode. They live apart from downloads, so removing an episode's audio
/// keeps its transcript, and they stay out of backups because they can be made again.
struct TranscriptStore: Sendable {
    let directory: URL

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        DownloadFilesystem.excludeFromBackup(directory)
    }

    static func applicationSupport(_ name: String) -> URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(name, isDirectory: true)
    }

    func load(_ episodeID: EpisodeID) -> TranscriptDocument? {
        guard let data = try? Data(contentsOf: fileURL(for: episodeID)) else { return nil }
        return try? JSONDecoder().decode(TranscriptDocument.self, from: data)
    }

    func save(_ document: TranscriptDocument, for episodeID: EpisodeID) throws {
        let url = fileURL(for: episodeID)
        try JSONEncoder().encode(document).write(to: url, options: .atomic)
        DownloadFilesystem.excludeFromBackup(url)
    }

    func contains(_ episodeID: EpisodeID) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: episodeID).path)
    }

    func remove(_ episodeID: EpisodeID) {
        try? FileManager.default.removeItem(at: fileURL(for: episodeID))
    }

    private func fileURL(for episodeID: EpisodeID) -> URL {
        let key = Data("\(episodeID.feedID.rawValue)\n\(episodeID.guid)".utf8)
        let name = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }
}
