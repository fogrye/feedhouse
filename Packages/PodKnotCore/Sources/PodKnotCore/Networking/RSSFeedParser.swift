import Foundation
#if canImport(FoundationXML)
@preconcurrency import FoundationXML
#endif

public struct RSSFeedParser: Sendable {
    static let maximumFeedByteCount = 20 * 1_024 * 1_024
    static let maximumEpisodeCount = 10_000

    public init() {}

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
            let description = item.contentEncoded?.nonEmpty ?? item.description?.nonEmpty
            episodes.append(Episode(
                guid: guid,
                title: episodeTitle,
                author: item.author?.nonEmpty,
                description: description,
                enclosureURL: enclosureURL,
                publicationDate: date(from: item.publicationDate),
                duration: duration(from: item.duration),
                artworkURL: item.artworkURL,
                chapters: chapters(from: item.chapterAttributes, fallbackHTML: description)
            ))
        }
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), !rejectedFeed, let title = delegate.channel.title?.nonEmpty else {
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
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
    private func chapters(
        from attributes: [(title: String, start: String)],
        fallbackHTML: String?
    ) -> [Chapter] {
        if !attributes.isEmpty {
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

        guard let fallbackHTML else { return [] }
        let lineBreakTags = #"<\s*br\s*/?\s*>|</\s*(?:p|div|li|h[1-6])\s*>"#
        let plainText = RSSFeedText.decodeHTMLEntities(
            fallbackHTML
                .replacingOccurrences(of: lineBreakTags, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        )
        guard let matcher = try? NSRegularExpression(
            pattern: #"^\s*((?:\d+:)?\d+:\d{2}(?:\.\d+)?)\s*(?:[-–—:]\s*)?(.+?)\s*$"#
        ) else {
            return []
        }

        var starts = Set<TimeInterval>()
        let parsed = plainText.components(separatedBy: .newlines).compactMap { line -> Chapter? in
            let range = NSRange(line.startIndex..., in: line)
            guard let match = matcher.firstMatch(in: line, range: range),
                  let startRange = Range(match.range(at: 1), in: line),
                  let titleRange = Range(match.range(at: 2), in: line),
                  let startTime = duration(from: String(line[startRange])),
                  starts.insert(startTime).inserted,
                  let title = String(line[titleRange]).nonEmpty
            else {
                return nil
            }
            return Chapter(title: title, startTime: startTime)
        }
        guard parsed.count >= 2 else { return [] }
        return parsed.sorted { $0.startTime < $1.startTime }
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
        guard var item = currentItem else { return }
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
        default: break
        }
        currentItem = item
    }

    private func updateChannel(value: String?, path: [String]) {
        switch path {
        case ["rss", "channel", "title"]: channel.title = value
        case ["rss", "channel", "itunes:author"]: channel.author = value
        case ["rss", "channel", "author"]: channel.author = channel.author ?? value
        case ["rss", "channel", "description"], ["rss", "channel", "itunes:summary"]:
            channel.description = value
        case ["rss", "channel", "copyright"]: channel.copyright = value
        case ["rss", "channel", "image", "url"]:
            channel.artworkURL = value.flatMap(URL.init(string:))
        case ["rss", "channel", "link"]:
            if let value,
               let url = URL(string: value),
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
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
