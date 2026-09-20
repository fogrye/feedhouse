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
