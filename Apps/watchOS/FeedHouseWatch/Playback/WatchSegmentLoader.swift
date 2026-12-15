import CryptoKit
import Foundation
import FeedHouseCore

/// Fetches an episode's listening segments for the Watch and keeps them in Caches, one file per episode and
/// segments URL. The Watch target doesn't compile the iPhone's `SegmentStore`, so this is the same rule set in
/// miniature: a cached answer younger than a day is used as it is, an older one is refreshed and still used
/// when the refresh fails, and an answer that isn't the segments JSON is neither used nor cached.
actor WatchSegmentLoader {
    private static let freshness: TimeInterval = 24 * 3_600

    func segments(for id: EpisodeID, url: URL) async -> [ListeningSegment] {
        let file = Self.cacheFile(for: id, url: url)
        let cached = (try? Data(contentsOf: file)).flatMap(ListeningSegmentsParser.parse)
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if let cached, let modified, Date().timeIntervalSince(modified) < Self.freshness { return cached }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        if let (data, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
           let fetched = ListeningSegmentsParser.parse(data) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return fetched
        }
        return cached ?? []
    }

    private static func cacheFile(for id: EpisodeID, url: URL) -> URL {
        let key = [id.feedID.rawValue, id.guid, url.absoluteString].joined(separator: "|")
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Segments", isDirectory: true)
            .appendingPathComponent("\(name).json")
    }
}
