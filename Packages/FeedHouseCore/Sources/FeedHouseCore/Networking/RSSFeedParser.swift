import Foundation
#if canImport(FoundationXML)
@preconcurrency import FoundationXML
#endif

public struct RSSFeedParser: Sendable {
    static let maximumFeedByteCount = 20 * 1_024 * 1_024
    static let maximumEpisodeCount = 10_000

    private let episodeLimit: Int?

    /// `episodeLimit` stops parsing once that many episodes are accepted, keeping the channel
    /// metadata read so far. The watch uses it to avoid materialising whole feeds; feeds list
    /// newest items first in practice, so the caller still sorts by date.
    public init(episodeLimit: Int? = nil) {
        self.episodeLimit = episodeLimit
    }

    public func parse(
        _ data: Data,
        requestedURL: URL,
        effectiveURL: URL? = nil
    ) -> Result<Podcast, LoadingFailure> {
        guard let requestedURL = FeedURLNormalizer.normalize(requestedURL),
              let effectiveURL = FeedURLNormalizer.normalize(effectiveURL ?? requestedURL)
        else {
            return .failure(.invalidInput)
        }

        guard data.count <= Self.maximumFeedByteCount else {
            return .failure(.invalidFeed)
        }

        var usedGUIDs = Set<String>()
        var episodes = [Episode]()
        var rejectedFeed = false
        var reachedEpisodeLimit = false
        let delegate = Delegate { item, parser in
            guard episodes.count < Self.maximumEpisodeCount else {
                rejectedFeed = true
                parser.abortParsing()
                return
            }
            guard let enclosureURL = item.enclosureURL,
                  let episodeTitle = item.title?.nonEmpty
            else {
                return
            }

            let guid = item.guid?.nonEmpty ?? enclosureURL.absoluteString
            guard usedGUIDs.insert(guid).inserted else {
                rejectedFeed = true
                parser.abortParsing()
                return
            }
            let episodeDuration = duration(from: item.duration)
            // Timestamp lists are lifted out of the notes even when explicit
            // chapters exist, so the notes never repeat the chapter list.
            let notes = (item.contentEncoded?.nonEmpty ?? item.description?.nonEmpty)
                .map { DescriptionChapters.extract(from: $0, duration: episodeDuration) }
            let explicitChapters = chapters(from: item.chapterAttributes)
            episodes.append(Episode(
                guid: guid,
                title: episodeTitle,
                author: item.author?.nonEmpty,
                description: notes?.notes,
                enclosureURL: enclosureURL,
                publicationDate: date(from: item.publicationDate),
                duration: episodeDuration,
                artworkURL: item.artworkURL,
                chapters: explicitChapters.isEmpty ? notes?.chapters ?? [] : explicitChapters,
                transcripts: item.transcripts,
                episodeType: item.episodeType.flatMap { EpisodeType(rawValue: $0.lowercased()) },
                segmentsURL: item.segmentsURL,
                chaptersURL: item.chaptersURL
            ))
            if let episodeLimit, episodes.count >= episodeLimit {
                reachedEpisodeLimit = true
                parser.abortParsing()
            }
        }
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let parsed = parser.parse()
        guard parsed || reachedEpisodeLimit, !rejectedFeed, let title = delegate.channel.title?.nonEmpty else {
            return .failure(.invalidFeed)
        }

        return .success(Podcast(
            requestedURL: requestedURL,
            effectiveURL: effectiveURL,
            title: title,
            author: delegate.channel.author?.nonEmpty,
            description: delegate.channel.description?.nonEmpty,
            artworkURL: delegate.channel.artworkURL,
            websiteURL: delegate.channel.websiteURL,
            categories: delegate.channel.categories,
            copyright: delegate.channel.copyright,
            declaredGUID: delegate.channel.guid,
            language: delegate.channel.language?.lowercased(),
            provider: delegate.channel.provider,
            episodes: episodes
        ))
    }

    private func date(from value: String?) -> Date? {
        guard let value = value?.nonEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return ISO8601DateFormatter().date(from: value)
    }

    private func duration(from value: String?) -> TimeInterval? {
        guard let value = value?.nonEmpty else { return nil }
        let parts = value.split(separator: ":")
        let seconds: Double?
        switch parts.count {
        case 1:
            seconds = Double(parts[0])
        case 2:
            guard let minutes = Double(parts[0]), let remainder = Double(parts[1]) else { return nil }
            seconds = minutes * 60 + remainder
        case 3:
            guard let hours = Double(parts[0]),
                  let minutes = Double(parts[1]),
                  let remainder = Double(parts[2])
            else {
                return nil
            }
            seconds = hours * 3_600 + minutes * 60 + remainder
        default:
            return nil
        }
        guard let seconds, seconds.isFinite, seconds >= 0, seconds <= ProgressRules.longestDuration else { return nil }
        return seconds
    }
    private func chapters(from attributes: [(title: String, start: String)]) -> [Chapter] {
        var starts = Set<TimeInterval>()
        return attributes.compactMap { attribute in
            guard let title = attribute.title.nonEmpty,
                  let startTime = duration(from: attribute.start),
                  starts.insert(startTime).inserted
            else {
                return nil
            }
            return Chapter(title: title, startTime: startTime)
        }
        .sorted { $0.startTime < $1.startTime }
    }

}

private final class Delegate: NSObject, XMLParserDelegate {
    struct Channel {
        var title: String?
        var author: String?
        var description: String?
        var artworkURL: URL?
        var websiteURL: URL?
        var categories = [PodcastCategory]()
        var copyright: String?
        var guid: String?
        var language: String?
        var provider: String?
        private var seenCategories = Set<PodcastCategory>()

        mutating func addCategory(_ category: PodcastCategory) {
            if seenCategories.insert(category).inserted {
                categories.append(category)
            }
        }
    }

    struct Item {
        var title: String?
        var author: String?
        var description: String?
        var contentEncoded: String?
        var guid: String?
        var enclosureURL: URL?
        var publicationDate: String?
        var duration: String?
        var artworkURL: URL?
        var chapterAttributes = [(title: String, start: String)]()
        var transcripts = [TranscriptLink]()
        var episodeType: String?
        var segmentsURL: URL?
        var chaptersURL: URL?
    }

    var channel = Channel()
    private let didFinishItem: (Item, XMLParser) -> Void
    private var currentItem: Item?
    private var elements = [String]()
    private var text = ""
    private var categoryFrames = [(name: String?, hasChildren: Bool)]()

    init(didFinishItem: @escaping (Item, XMLParser) -> Void) {
        self.didFinishItem = didFinishItem
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let qualifiedElement = (qName ?? elementName).lowercased()
        elements.append(qualifiedElement)
        if qualifiedElement == "itunes:category",
           elements.prefix(2) == ["rss", "channel"],
           elements.dropFirst(2).allSatisfy({ $0 == "itunes:category" }),
           categoryFrames.count == elements.count - 3 {
            let name = attributeDict["text"]?.nonEmpty
            if categoryFrames.isEmpty || categoryFrames.last?.name != nil {
                categoryFrames.append((name: name, hasChildren: false))
                if name != nil, categoryFrames.count > 1 {
                    categoryFrames[categoryFrames.count - 2].hasChildren = true
                }
            }
        }
        text = ""

        if elements == ["rss", "channel", "item"] {
            currentItem = Item()
        } else if elements == ["rss", "channel", "item", "enclosure"],
                  let url = URL(string: attributeDict["url"] ?? ""), url.scheme != nil {
            currentItem?.enclosureURL = url
        } else if qualifiedElement == "itunes:image",
                  let href = attributeDict["href"].flatMap(URL.init(string:)) {
            if elements == ["rss", "channel", "item", "itunes:image"] {
                currentItem?.artworkURL = href
            } else if elements == ["rss", "channel", "itunes:image"] {
                channel.artworkURL = href
            }
        } else if elements == ["rss", "channel", "item", "psc:chapters", "psc:chapter"],
                  let start = attributeDict["start"],
                  let title = attributeDict["title"] {
            currentItem?.chapterAttributes.append((title: title, start: start))
        } else if elements == ["rss", "channel", "item", "podcast:transcript"],
                  let url = URL(string: attributeDict["url"]?.nonEmpty ?? ""), url.scheme != nil,
                  let type = attributeDict["type"]?.nonEmpty {
            currentItem?.transcripts.append(TranscriptLink(
                url: url,
                mimeType: type,
                language: attributeDict["language"]?.nonEmpty?.lowercased(),
                rel: attributeDict["rel"]?.nonEmpty
            ))
        } else if elements == ["rss", "channel", "item", "feedhouse:segments"],
                  let url = URL(string: attributeDict["url"]?.nonEmpty ?? ""), url.scheme != nil {
            currentItem?.segmentsURL = url
        } else if elements == ["rss", "channel", "item", "podcast:chapters"],
                  let url = URL(string: attributeDict["url"]?.nonEmpty ?? ""), url.scheme != nil {
            currentItem?.chaptersURL = url
        }

    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(bytes: CDATABlock, encoding: .utf8) {
            text += value
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let path = elements
        let value = text.nonEmpty
        if path.last == "itunes:category",
           path.prefix(2) == ["rss", "channel"],
           categoryFrames.count == path.count - 2,
           let frame = categoryFrames.popLast() {
            if let name = frame.name, !frame.hasChildren {
                let parent = categoryFrames.compactMap(\.name).joined(separator: " › ").nonEmpty
                channel.addCategory(PodcastCategory(name: name, parent: parent))
            }
        }
        if path == ["rss", "channel", "category"], let value {
            channel.addCategory(PodcastCategory(name: value))
        }

        if path.count == 4, path.prefix(3) == ["rss", "channel", "item"] {
            updateCurrentItem(element: path[3], value: value)
        } else if path.count == 3, path.prefix(2) == ["rss", "channel"] {
            updateChannel(value: value, path: path)
        } else if path == ["rss", "channel", "image", "url"] {
            updateChannel(value: value, path: path)
        }

        if path == ["rss", "channel", "item"], let item = currentItem {
            didFinishItem(item, parser)
            currentItem = nil
        }
        _ = elements.popLast()
        text = ""
    }

    private func updateCurrentItem(element: String, value: String?) {
        // An empty element (e.g. `<itunes:summary/>` after `<description>`) never erases what a sibling set.
        guard var item = currentItem, let value else { return }
        switch element {
        case "title": item.title = value
        case "itunes:author": item.author = value
        // Plain <author> is common in feeds without the iTunes namespace; it never overrides itunes:author.
        case "author": item.author = item.author ?? value
        case "description", "itunes:summary": item.description = value
        case "content:encoded": item.contentEncoded = value
        case "guid": item.guid = value
        case "pubdate": item.publicationDate = value
        case "itunes:duration": item.duration = value
        case "itunes:episodetype": item.episodeType = value
        default: break
        }
        currentItem = item
    }

    private func updateChannel(value: String?, path: [String]) {
        guard let value else { return }
        switch path {
        case ["rss", "channel", "title"]: channel.title = value
        case ["rss", "channel", "itunes:author"]: channel.author = value
        case ["rss", "channel", "author"]: channel.author = channel.author ?? value
        case ["rss", "channel", "description"], ["rss", "channel", "itunes:summary"]:
            channel.description = value
        case ["rss", "channel", "copyright"]: channel.copyright = value
        case ["rss", "channel", "podcast:guid"]: channel.guid = value
        case ["rss", "channel", "language"]: channel.language = value
        case ["rss", "channel", "feedhouse:provider"]: channel.provider = value
        case ["rss", "channel", "image", "url"]:
            channel.artworkURL = URL(string: value) ?? channel.artworkURL
        case ["rss", "channel", "link"]:
            if let url = URL(string: value),
               let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme),
               let host = url.host, !host.isEmpty {
                channel.websiteURL = url
            }
        default: break
        }
    }
}

public enum RSSFeedText {
    public static func decodeHTMLEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        return value.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&#xA0;", with: " ")
            .replacingOccurrences(of: "&#xa0;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// Replaces every `<…>` tag; an empty `<>` is not a tag.
    public static func strippingTags(_ value: String, replacement: String = "") -> String {
        value.replacingOccurrences(of: #"<[^>]+>"#, with: replacement, options: .regularExpression)
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
