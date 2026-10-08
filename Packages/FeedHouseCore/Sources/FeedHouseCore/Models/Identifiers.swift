import CryptoKit
import Foundation

public struct FeedID: Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct EpisodeID: Codable, Hashable, Sendable {
    public let feedID: FeedID
    public let guid: String

    public init(feedID: FeedID, guid: String) {
        self.feedID = feedID
        self.guid = guid
    }
}

/// A podcast's identity across devices and hosts: the Podcasting 2.0 `<podcast:guid>`, or, for feeds that don't
/// declare one, the UUIDv5 the specification derives from the feed URL. Unlike `FeedID`, which each library
/// assigns when it follows a podcast, every device computes the same value.
public enum PodcastGUID {
    /// The namespace the Podcasting 2.0 specification fixes for guids derived from feed URLs.
    static let namespace = UUID(uuidString: "ead4c236-bf58-58c6-a2c6-a6b28d128cb6")!

    /// A declared guid, trimmed and lowercased; nil when the feed's value is empty.
    public static func declared(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        return value
    }

    /// The specification's derived guid: UUIDv5 of the feed URL without its scheme and trailing slashes.
    public static func derived(from feedURL: URL) -> String {
        var name = feedURL.absoluteString
        if let range = name.range(of: "://") { name = String(name[range.upperBound...]) }
        while name.hasSuffix("/") { name.removeLast() }
        return uuidV5(namespace: namespace, name: name).uuidString.lowercased()
    }

    /// A name-based (version 5) UUID: stable for the same namespace and name.
    public static func uuidV5(namespace: UUID, name: String) -> UUID {
        var input = withUnsafeBytes(of: namespace.uuid) { Array($0) }
        input.append(contentsOf: Array(name.utf8))
        var bytes = Array(Insecure.SHA1.hash(data: input).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
