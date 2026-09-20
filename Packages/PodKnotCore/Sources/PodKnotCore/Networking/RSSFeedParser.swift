import Foundation
#if canImport(FoundationXML)
@preconcurrency import FoundationXML
#endif

public struct RSSFeedParser: Sendable {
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

        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let title = delegate.channel.title?.nonEmpty else {
            return .failure(.invalidFeed)
        }

        var usedGUIDs = Set<String>()
        var episodes = [Episode]()
        for item in delegate.items {
            guard let enclosureURL = item.enclosureURL,
                  let episodeTitle = item.title?.nonEmpty
            else {
                continue
            }

            let guid = item.guid?.nonEmpty ?? enclosureURL.absoluteString
            guard usedGUIDs.insert(guid).inserted else {
                return .failure(.invalidFeed)
            }
            episodes.append(Episode(
                guid: guid,
                title: episodeTitle,
                author: item.author?.nonEmpty,
                description: item.contentEncoded?.nonEmpty ?? item.description?.nonEmpty,
                enclosureURL: enclosureURL,
                publicationDate: date(from: item.publicationDate),
                duration: duration(from: item.duration),
                artworkURL: item.artworkURL,
                chapters: chapters(from: item.chapterAttributes)
            ))
        }

        return .success(Podcast(
            requestedURL: requestedURL,
            effectiveURL: effectiveURL,
            title: title,
            author: delegate.channel.author?.nonEmpty,
            description: delegate.channel.description?.nonEmpty,
            artworkURL: delegate.channel.artworkURL,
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
            guard let hours = Double(parts[0]), let minutes = Double(parts[1]), let remainder = Double(parts[2]) else { return nil }
            seconds = hours * 3_600 + minutes * 60 + remainder
        default:
            return nil
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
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
    var items = [Item]()
    private var currentItem: Item?
    private var elements = [String]()
    private var text = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let isPodloveChapter = qName?.lowercased() == "psc:chapter" || elementName.lowercased() == "psc:chapter"
        let qualifiedElement = (qName ?? elementName).lowercased()
        let element = qualifiedElement.rssName
        elements.append(element)
        text = ""

        if element == "item" {
            currentItem = Item()
        } else if element == "enclosure", let url = URL(string: attributeDict["url"] ?? ""), url.scheme != nil {
            currentItem?.enclosureURL = url
        } else if element == "image", let href = attributeDict["href"].flatMap(URL.init(string:)) {
            if currentItem != nil {
                currentItem?.artworkURL = href
            } else {
                channel.artworkURL = href
            }
        } else if isPodloveChapter,
                  let start = attributeDict["start"],
                  let title = attributeDict["title"] {
            currentItem?.chapterAttributes.append((title: title, start: start))
        }

    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let element = (qName ?? elementName).rssName
        let value = text.nonEmpty
        let path = elements

        if var item = currentItem {
            switch element {
            case "title": item.title = value
            case "author": item.author = value
            case "description": item.description = value
            case "encoded": item.contentEncoded = value
            case "guid": item.guid = value
            case "pubdate": item.publicationDate = value
            case "duration": item.duration = value
            default: break
            }
            currentItem = item
        } else {
            switch element {
            case "title": channel.title = value
            case "author": channel.author = value
            case "description": channel.description = value
            case "url" where path.suffix(2) == ["image", "url"]:
                channel.artworkURL = value.flatMap(URL.init(string:))
            default: break
            }
        }

        if element == "item", let item = currentItem {
            items.append(item)
            currentItem = nil
        }
        _ = elements.popLast()
        text = ""
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var rssName: String {
        split(separator: ":").last.map(String.init)?.lowercased() ?? lowercased()
    }
}
