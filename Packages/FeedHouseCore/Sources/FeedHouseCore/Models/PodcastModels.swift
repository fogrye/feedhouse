import Foundation

public struct PodcastCategory: Codable, Hashable, Sendable {
    public let name: String
    public let parent: String?

    public init(name: String, parent: String? = nil) {
        self.name = name
        self.parent = parent
    }

    public var displayName: String {
        parent.map { "\($0) › \(name)" } ?? name
    }
}

public struct Podcast: Codable, Hashable, Sendable {
    public let requestedURL: URL
    public let effectiveURL: URL
    public let title: String
    public let author: String?
    public let description: String?
    public let artworkURL: URL?
    public let websiteURL: URL?
    public let categories: [PodcastCategory]
    public let copyright: String?
    /// The feed's own `<podcast:guid>`, when it declares one.
    public let declaredGUID: String?
    /// The channel's `<language>`, lowercased (for example `en-us`).
    public let language: String?
    /// The proxy source that alone has this show (`<feedhouse:provider>`); its original address is a web page.
    public let provider: String?
    public let episodes: [Episode]

    /// The podcast's identity across devices: its declared guid, or the one derived from its feed URL.
    public var guid: String {
        declaredGUID ?? PodcastGUID.derived(from: effectiveURL)
    }

    public init(
        requestedURL: URL,
        effectiveURL: URL,
        title: String,
        author: String? = nil,
        description: String? = nil,
        artworkURL: URL? = nil,
        websiteURL: URL? = nil,
        categories: [PodcastCategory] = [],
        copyright: String? = nil,
        declaredGUID: String? = nil,
        language: String? = nil,
        provider: String? = nil,
        episodes: [Episode]
    ) {
        self.requestedURL = requestedURL
        self.effectiveURL = effectiveURL
        self.title = title
        self.author = author
        self.description = description
        self.websiteURL = websiteURL
        self.artworkURL = artworkURL
        self.episodes = episodes
        self.categories = categories
        self.copyright = copyright
        self.declaredGUID = PodcastGUID.declared(declaredGUID)
        self.language = language
        self.provider = provider
    }

    private enum CodingKeys: String, CodingKey {
        case requestedURL, effectiveURL, title, author, description, artworkURL, websiteURL, episodes, categories, copyright
        case declaredGUID, language, provider
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestedURL = try container.decode(URL.self, forKey: .requestedURL)
        effectiveURL = try container.decode(URL.self, forKey: .effectiveURL)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        websiteURL = try container.decodeIfPresent(URL.self, forKey: .websiteURL)
        episodes = try container.decode([Episode].self, forKey: .episodes)
        categories = try container.decodeIfPresent([PodcastCategory].self, forKey: .categories) ?? []
        copyright = try container.decodeIfPresent(String.self, forKey: .copyright)
        declaredGUID = try container.decodeIfPresent(String.self, forKey: .declaredGUID)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
    }

}

public enum EpisodeType: String, Codable, Sendable { case full, trailer, bonus }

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
    public let transcripts: [TranscriptLink]
    /// The feed's `<itunes:episodeType>`; nil when absent or not one of the known values.
    public let episodeType: EpisodeType?
    /// The feed's `<feedhouse:segments url>`: where the episode's published sections can be fetched.
    public let segmentsURL: URL?
    /// The item's `<podcast:chapters url>`: a Podcasting 2.0 JSON chapters file, used when the feed has no inline chapters.
    public let chaptersURL: URL?

    public init(
        guid: String,
        title: String,
        author: String? = nil,
        description: String? = nil,
        enclosureURL: URL,
        publicationDate: Date? = nil,
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        chapters: [Chapter] = [],
        transcripts: [TranscriptLink] = [],
        episodeType: EpisodeType? = nil,
        segmentsURL: URL? = nil,
        chaptersURL: URL? = nil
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
        self.transcripts = transcripts
        self.episodeType = episodeType
        self.segmentsURL = segmentsURL
        self.chaptersURL = chaptersURL
    }

    private enum CodingKeys: String, CodingKey {
        case guid, title, author, description, enclosureURL, publicationDate, duration, artworkURL, chapters
        case transcripts, episodeType, segmentsURL, chaptersURL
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
        transcripts = try container.decodeIfPresent([TranscriptLink].self, forKey: .transcripts) ?? []
        episodeType = try container.decodeIfPresent(EpisodeType.self, forKey: .episodeType)
        segmentsURL = try container.decodeIfPresent(URL.self, forKey: .segmentsURL)
        chaptersURL = try container.decodeIfPresent(URL.self, forKey: .chaptersURL)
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
    public let categories: [PodcastCategory]

    public init(
        title: String,
        author: String? = nil,
        artworkURL: URL? = nil,
        feedURL: URL,
        latestReleaseDate: Date? = nil,
        categories: [PodcastCategory] = []
    ) {
        self.title = title
        self.author = author
        self.artworkURL = artworkURL
        self.feedURL = feedURL
        self.latestReleaseDate = latestReleaseDate
        self.categories = categories
    }

    private enum CodingKeys: String, CodingKey {
        case title, author, artworkURL, feedURL, latestReleaseDate, categories
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        artworkURL = try container.decodeIfPresent(URL.self, forKey: .artworkURL)
        feedURL = try container.decode(URL.self, forKey: .feedURL)
        latestReleaseDate = try container.decodeIfPresent(Date.self, forKey: .latestReleaseDate)
        categories = try container.decodeIfPresent([PodcastCategory].self, forKey: .categories) ?? []
    }
}

/// A ranked entry from Apple's top-podcasts chart; the feed comes from a separate lookup by `appleID`.
public struct ChartPodcast: Hashable, Sendable {
    public let appleID: Int
    public let title: String
    public let author: String?
    public let summary: String?

    public init(appleID: Int, title: String, author: String? = nil, summary: String? = nil) {
        self.appleID = appleID
        self.title = title
        self.author = author
        self.summary = summary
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
