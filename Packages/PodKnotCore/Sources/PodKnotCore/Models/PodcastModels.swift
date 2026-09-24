import Foundation

public struct Podcast: Codable, Hashable, Sendable {
    public let requestedURL: URL
    public let effectiveURL: URL
    public let title: String
    public let author: String?
    public let description: String?
    public let artworkURL: URL?
    public let episodes: [Episode]

    public init(
        requestedURL: URL,
        effectiveURL: URL,
        title: String,
        author: String? = nil,
        description: String? = nil,
        artworkURL: URL? = nil,
        episodes: [Episode]
    ) {
        self.requestedURL = requestedURL
        self.effectiveURL = effectiveURL
        self.title = title
        self.author = author
        self.description = description
        self.artworkURL = artworkURL
        self.episodes = episodes
    }
}

public struct Episode: Codable, Hashable, Sendable {
    /// The RSS GUID, or the enclosure URL when the feed provides no usable GUID.
    public let guid: String
    public let title: String
    public let author: String?
    public let description: String?
    public let enclosureURL: URL
    public let publicationDate: Date?
    public let duration: TimeInterval?
    public let artworkURL: URL?
    public let chapters: [Chapter]

    public init(
        guid: String,
        title: String,
        author: String? = nil,
        description: String? = nil,
        enclosureURL: URL,
        publicationDate: Date? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        chapters: [Chapter] = []
    ) {
        self.guid = guid
        self.title = title
        self.author = author
        self.description = description
        self.enclosureURL = enclosureURL
        self.publicationDate = publicationDate
        self.duration = duration
        self.artworkURL = artworkURL
        self.chapters = chapters
    }

    private enum CodingKeys: String, CodingKey {
        case guid, title, author, description, enclosureURL, publicationDate, duration, artworkURL, chapters
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guid = try container.decode(String.self, forKey: .guid)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        enclosureURL = try container.decode(URL.self, forKey: .enclosureURL)
        publicationDate = try container.decodeIfPresent(Date.self, forKey: .publicationDate)
        duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        chapters = try container.decodeIfPresent([Chapter].self, forKey: .chapters) ?? []
    }
    public func id(for feedID: FeedID) -> EpisodeID {
        EpisodeID(feedID: feedID, guid: guid)
    }
}

public struct DirectoryPodcast: Codable, Hashable, Sendable {
    public let title: String
    public let author: String?
    public let artworkURL: URL?
    public let feedURL: URL
    public let latestReleaseDate: Date?

    public init(
        title: String,
        author: String? = nil,
        artworkURL: URL? = nil,
        feedURL: URL,
        latestReleaseDate: Date? = nil
    ) {
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.feedURL = feedURL
        self.latestReleaseDate = latestReleaseDate
    }
}

public enum LoadingFailure: Error, Sendable, Equatable {
    case invalidInput
    case transport(URLError.Code)
    case httpStatus(Int)
    case decoding
    case invalidFeed
}

public enum DirectorySearchOutcome: Sendable, Equatable {
    case success([DirectoryPodcast])
    case noResults
    case failure(LoadingFailure)
}

public enum FeedPreviewOutcome: Sendable, Equatable {
    case success(Podcast)
    case failure(LoadingFailure)
}

public struct FeedRequestValidators: Sendable, Equatable {
    public let etag: String?
    public let lastModified: String?

    public init(etag: String? = nil, lastModified: String? = nil) {
        self.etag = etag
        self.lastModified = lastModified
    }
}

public struct FeedResponseMetadata: Sendable, Equatable {
    public let etag: String?
    public let lastModified: String?
    public let cacheExpiration: Date?
    public let retryAfter: Date?

    public init(
        etag: String? = nil,
        lastModified: String? = nil,
        cacheExpiration: Date? = nil,
        retryAfter: Date? = nil
    ) {
        self.etag = etag
        self.lastModified = lastModified
        self.cacheExpiration = cacheExpiration
        self.retryAfter = retryAfter
    }
}

public enum FeedFetchOutcome: Sendable, Equatable {
    case modified(Podcast, FeedResponseMetadata)
    case notModified(FeedResponseMetadata)
    case failure(LoadingFailure, FeedResponseMetadata? = nil)
}

public enum FeedURLNormalizer {
    public static func normalize(_ rawValue: String) -> URL? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        return normalize(URL(string: candidate))
    }

    public static func normalize(_ url: URL?) -> URL? {
        guard let url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        components.scheme = scheme
        components.host = host.lowercased()
        components.fragment = nil
        if (scheme == "http" && components.port == 80)
            || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.url
    }
}
