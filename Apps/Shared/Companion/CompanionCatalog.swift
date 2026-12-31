import CryptoKit
import Foundation
import FeedHouseCore

/// The iPhone's recent window of its library, sent to the watch under the iPhone's feed IDs, so an episode
/// has the same ID on both devices and listening updates apply on either side.
struct CompanionCatalog: Codable, Equatable, Sendable {
    struct Feed: Codable, Equatable, Sendable {
        let feedID: FeedID
        /// The podcast with only the episodes in the window.
        let podcast: Podcast
        /// Listening state of the window's episodes, by episode guid.
        let listening: [String: ListeningState]
    }

    let feeds: [Feed]
    /// A complete catalog replaces the watch's follows; a page from "Load more" only adds episodes.
    let complete: Bool
    /// When the iPhone cut this catalog.
    let createdAt: Date
    /// `contentDigest` of the whole complete catalog, so the watch can tell it already holds this content. Nil
    /// for a page from "Load more" and from iPhone builds that predate it.
    var digest: String?
    /// Feeds of the podcasts in a group that keeps its newest episodes on the Watch, sorted. Only a complete
    /// catalog carries it; the Watch downloads from these feeds after importing the catalog. Absent from iPhone
    /// builds that predate groups, which decodes as none.
    var keptFeedIDs: [FeedID]

    init(
        feeds: [Feed], complete: Bool, createdAt: Date = Date(), digest: String? = nil, keptFeedIDs: [FeedID] = []
    ) {
        self.feeds = feeds
        self.complete = complete
        self.createdAt = createdAt
        self.digest = digest
        self.keptFeedIDs = Self.normalized(keptFeedIDs)
    }

    /// Unique and sorted, so equal sets encode and hash equally.
    static func normalized(_ feedIDs: [FeedID]) -> [FeedID] {
        Set(feedIDs).sorted { $0.rawValue < $1.rawValue }
    }

    /// What the watch stores, without listening state, so a playback checkpoint doesn't resend the catalog.
    var contentKey: [Podcast] { feeds.map(\.podcast) }

    /// SHA-256 (hex) of `contentKey` and the kept feeds, stable across launches and devices: sorted keys and a
    /// fixed date format. Listening state and `createdAt` aren't in it, so playback progress never changes it, but
    /// a change in which feeds are kept does, so it reaches the watch. A catalog that keeps nothing hashes its
    /// podcasts alone, as builds before groups did. Compute it from the whole catalog, before `pages` cuts it,
    /// since a page may lose descriptions. Nil if the content can't be encoded, which makes the watch pull
    /// instead of trusting a digest.
    var contentDigest: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .secondsSince1970
        let data: Data
        do {
            if keptFeedIDs.isEmpty {
                data = try encoder.encode(contentKey)
            } else {
                data = try encoder.encode(DigestContent(podcasts: contentKey, keptFeedIDs: Self.normalized(keptFeedIDs)))
            }
        } catch {
            return nil
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct DigestContent: Encodable {
        let podcasts: [Podcast]
        let keptFeedIDs: [FeedID]
    }

    private enum CodingKeys: String, CodingKey {
        case feeds, complete, createdAt, digest, keptFeedIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            feeds: try container.decode([Feed].self, forKey: .feeds),
            complete: try container.decode(Bool.self, forKey: .complete),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            digest: try container.decodeIfPresent(String.self, forKey: .digest),
            keptFeedIDs: try container.decodeIfPresent([FeedID].self, forKey: .keptFeedIDs) ?? []
        )
    }

    var episodeIDs: Set<EpisodeID> {
        Set(feeds.flatMap { feed in feed.podcast.episodes.map { EpisodeID(feedID: feed.feedID, guid: $0.guid) } })
    }
}

/// One page of the iPhone's complete catalog, as the watch pulls it over a message reply.
struct CompanionCatalogPage: Codable, Equatable, Sendable {
    /// Identifies the catalog this page belongs to; later pages of a different generation are refused.
    let generation: UUID
    let index: Int
    /// Total pages, at least 1: an empty library is one page with no feeds.
    let count: Int
    /// The `createdAt` of the catalog this page's generation was cut from.
    let createdAt: Date
    /// The `contentDigest` of the whole catalog this page's generation was cut from; absent from older builds.
    var digest: String? = nil
    /// The catalog's `keptFeedIDs`; absent from iPhone builds that predate groups.
    var keptFeedIDs: [FeedID] = []
    let feeds: [CompanionCatalog.Feed]

    private enum CodingKeys: String, CodingKey {
        case generation, index, count, createdAt, digest, keptFeedIDs, feeds
    }

    init(
        generation: UUID, index: Int, count: Int, createdAt: Date, digest: String? = nil,
        keptFeedIDs: [FeedID] = [], feeds: [CompanionCatalog.Feed]
    ) {
        self.generation = generation
        self.index = index
        self.count = count
        self.createdAt = createdAt
        self.digest = digest
        self.keptFeedIDs = keptFeedIDs
        self.feeds = feeds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generation: try container.decode(UUID.self, forKey: .generation),
            index: try container.decode(Int.self, forKey: .index),
            count: try container.decode(Int.self, forKey: .count),
            createdAt: try container.decode(Date.self, forKey: .createdAt),
            digest: try container.decodeIfPresent(String.self, forKey: .digest),
            keptFeedIDs: try container.decodeIfPresent([FeedID].self, forKey: .keptFeedIDs) ?? [],
            feeds: try container.decode([CompanionCatalog.Feed].self, forKey: .feeds)
        )
    }
}

extension CompanionCatalog {
    /// Bytes of JSON-encoded feeds allowed in one message reply; WatchConnectivity rejects messages near 64 KB.
    static let messageBudget = 40_000

    /// Splits feeds, in order, into pages whose encoded feeds fit `budget`. A feed larger than the budget on its
    /// own goes alone on a page with its episode descriptions emptied (and the podcast description too if it is
    /// still too large). Always returns at least one page.
    static func pages(_ feeds: [Feed], budget: Int = messageBudget) -> [[Feed]] {
        let encoder = JSONEncoder()
        func size(_ feed: Feed) -> Int { (try? encoder.encode(feed).count) ?? Int.max }
        var pages: [[Feed]] = []
        var current: [Feed] = []
        // A JSON array is its elements, a comma between each pair and the brackets.
        var currentSize = 2
        func flush() {
            guard !current.isEmpty else { return }
            pages.append(current)
            current = []
            currentSize = 2
        }
        for feed in feeds {
            var fitted = feed
            var feedSize = size(fitted)
            if feedSize > budget {
                fitted = fitted.withoutDescriptions(includingPodcast: false)
                feedSize = size(fitted)
                if feedSize > budget {
                    fitted = fitted.withoutDescriptions(includingPodcast: true)
                    feedSize = size(fitted)
                }
                flush()
                pages.append([fitted])
                continue
            }
            if currentSize + (current.isEmpty ? 0 : 1) + feedSize > budget { flush() }
            currentSize += (current.isEmpty ? 0 : 1) + feedSize
            current.append(fitted)
        }
        flush()
        return pages.isEmpty ? [[]] : pages
    }

    /// Show notes as the watch displays them: line breaks for block tags, tags stripped, entities decoded,
    /// trimmed and cut to `limit` characters. Nil when nothing is left.
    static func plainText(_ source: String?, limit: Int) -> String? {
        guard let source else { return nil }
        let paragraphs = source.replacingOccurrences(of: #"(?i)<(?:br\s*/?|/p|/div|/li|/h[1-6])\s*>"#,
                                                     with: "\n", options: .regularExpression)
        let text = RSSFeedText.decodeHTMLEntities(RSSFeedText.strippingTags(paragraphs))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(text.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }
}

private extension CompanionCatalog.Feed {
    /// Every episode description emptied, and the podcast's own too when `includingPodcast`.
    func withoutDescriptions(includingPodcast: Bool) -> CompanionCatalog.Feed {
        CompanionCatalog.Feed(
            feedID: feedID, podcast: podcast.withoutDescriptions(includingPodcast: includingPodcast),
            listening: listening
        )
    }
}

private extension Podcast {
    func withoutDescriptions(includingPodcast: Bool) -> Podcast {
        Podcast(
            requestedURL: requestedURL, effectiveURL: effectiveURL, title: title, author: author,
            description: includingPodcast ? nil : description, artworkURL: artworkURL, websiteURL: websiteURL,
            categories: categories, copyright: copyright, declaredGUID: declaredGUID, language: language,
            provider: provider,
            episodes: episodes.map {
                Episode(
                    guid: $0.guid, title: $0.title, author: $0.author, description: nil,
                    enclosureURL: $0.enclosureURL, publicationDate: $0.publicationDate, duration: $0.duration,
                    artworkURL: $0.artworkURL, chapters: $0.chapters, transcripts: $0.transcripts,
                    episodeType: $0.episodeType, segmentsURL: $0.segmentsURL, chaptersURL: $0.chaptersURL
                )
            }
        )
    }
}
