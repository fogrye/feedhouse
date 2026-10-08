import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
import XCTest
@testable import FeedHouseCore

/// Opt-in probe that runs the real parser over real feeds and reports what it drops or mangles.
///
///     FEEDHOUSE_REAL_FEEDS=1 swift test --package-path Packages/FeedHouseCore --filter ZZRealFeedsProbe
///
/// Feeds come from `FEEDHOUSE_REAL_FEEDS_FILE` (default `.build/RealFeeds/feeds.txt`, one URL per line) plus
/// Apple's US top-100 chart. Raw XML lands in `.build/RealFeeds/raw/`, the summary in `.build/RealFeeds/<time>.json`;
/// a feed whose parsed count drops while its raw count doesn't, compared with the previous summary, fails the test.
final class ZZRealFeedsProbe: XCTestCase {
    func testRealFeedsKeepWhatTheirXMLDeclares() async throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["FEEDHOUSE_REAL_FEEDS"] == "1", "Set FEEDHOUSE_REAL_FEEDS=1 to probe real feeds")

        let directory = repositoryRoot.appending(path: ".build/RealFeeds")
        let rawDirectory = directory.appending(path: "raw")
        try FileManager.default.createDirectory(at: rawDirectory, withIntermediateDirectories: true)
        let listFile = environment["FEEDHOUSE_REAL_FEEDS_FILE"].map { URL(fileURLWithPath: $0) }
            ?? directory.appending(path: "feeds.txt")

        var feeds: [(url: URL, source: String)] = []
        var seen = Set<URL>()
        for url in subscriptionURLs(listFile) where seen.insert(url).inserted {
            feeds.append((url, "subscription"))
        }
        for url in await chartURLs() where seen.insert(url).inserted {
            feeds.append((url, "chart"))
        }
        print("Probing \(feeds.count) feeds (\(feeds.filter { $0.source == "subscription" }.count) subscriptions)")

        let session = URLSession(configuration: probeConfiguration)
        var fetched: [FetchedFeed] = []
        await withTaskGroup(of: FetchedFeed.self) { group in
            var pending = feeds.makeIterator()
            for _ in 0 ..< 8 {
                guard let feed = pending.next() else { break }
                group.addTask { await fetchFeed(feed.url, source: feed.source, session: session, into: rawDirectory) }
            }
            for await result in group {
                fetched.append(result)
                if let feed = pending.next() {
                    group.addTask { await fetchFeed(feed.url, source: feed.source, session: session, into: rawDirectory) }
                }
            }
        }
        let order = Dictionary(uniqueKeysWithValues: feeds.enumerated().map { ($1.url, $0) })
        let results = fetched.sorted { order[$0.url, default: 0] < order[$1.url, default: 0] }.map(probe)

        let previous = try latestSummary(in: directory)
        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = stampFormatter.string(from: Date())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: directory.appending(path: "\(stamp).json"))

        printReport(results)
        let regressions = previous.map { findRegressions(from: $0, to: results) } ?? []
        print(previous == nil ? "\nNo previous summary; regressions start with the next run." : "\nRegressions: \(regressions.count)")
        for line in regressions {
            print("  " + line)
        }
        XCTAssertTrue(regressions.isEmpty, regressions.joined(separator: "\n"))
        print("\nSummary: .build/RealFeeds/\(stamp).json")
    }
}

// MARK: - Sources

private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

private var probeConfiguration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 180
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpAdditionalHeaders = ["User-Agent": "FeedHouse/1"]
    return configuration
}

private func subscriptionURLs(_ file: URL) -> [URL] {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        print("No feed list at \(file.path); probing charts only")
        return []
    }
    return text.split(whereSeparator: \.isNewline).compactMap { line in
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix("#") ? nil : FeedURLNormalizer.normalize(line)
    }
}

private func chartURLs() async -> [URL] {
    let client = PodcastDirectoryClient(session: URLSession(configuration: probeConfiguration))
    do {
        let chart = try await client.topPodcasts(country: "us", limit: 100).get()
        let podcasts = try await client.lookup(ids: chart.map(\.appleID)).get()
        return chart.compactMap { podcasts[$0.appleID]?.feedURL }
    } catch {
        print("Apple chart unavailable (\(error)); probing the feed list only")
        return []
    }
}

// MARK: - Fetching

private struct FetchedFeed: Sendable {
    let url: URL
    let source: String
    var finalURL: URL?
    var error: String?
    var rawFile: URL?
}

private func fetchFeed(_ url: URL, source: String, session: URLSession, into directory: URL) async -> FetchedFeed {
    var result = FetchedFeed(url: url, source: source)
    do {
        let (data, response) = try await session.data(from: url)
        result.finalURL = response.url
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else {
            result.error = "HTTP \(status)"
            return result
        }
        // ponytail: FNV-1a keeps raw file names stable across runs; collisions would only overwrite a raw copy.
        let hash = url.absoluteString.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let file = directory.appending(path: "\(source)-\(url.host ?? "feed")-\(String(hash, radix: 16)).xml")
        try data.write(to: file)
        result.rawFile = file
    } catch let error as URLError {
        result.error = error.code == .timedOut ? "timeout" : "URLError \(error.code.rawValue) \(error.localizedDescription)"
    } catch {
        result.error = "\(error)"
    }
    return result
}

// MARK: - Comparing

private struct Count: Codable, Equatable {
    var raw = 0
    var parsed = 0
}

private struct FeedResult: Codable {
    let url: String
    let source: String
    let host: String
    var title: String?
    var rawFile: String?
    var bytes = 0
    var finalURL: String?
    var error: String?
    var counts: [String: Count] = [:]
    var samples: [String: [String]] = [:]
    var notes: [String] = []

    var mismatches: [String] {
        counts.keys.sorted().filter { counts[$0]?.raw != counts[$0]?.parsed }
    }

    mutating func count(_ metric: String, raw: Bool, parsed: Bool, sample: @autoclosure () -> String) {
        guard raw else { return }
        counts[metric, default: Count()].raw += 1
        if parsed {
            counts[metric, default: Count()].parsed += 1
        } else if samples[metric, default: []].count < 5 {
            samples[metric, default: []].append(String(sample().prefix(160)))
        }
    }
}

private func probe(_ feed: FetchedFeed) -> FeedResult {
    var result = FeedResult(url: feed.url.absoluteString, source: feed.source, host: feed.url.host ?? "?")
    result.error = feed.error
    if let finalURL = FeedURLNormalizer.normalize(feed.finalURL), finalURL != feed.url {
        result.finalURL = finalURL.absoluteString
        result.notes.append("redirected to \(finalURL.host ?? "?")")
    }
    guard let file = feed.rawFile, let data = try? Data(contentsOf: file) else { return result }
    result.rawFile = file.lastPathComponent
    result.bytes = data.count

    let raw = RawFeed(data)
    let channel = raw.channel
    result.title = channel["title"]
    if let error = raw.error { result.notes.append("XML error: \(error)") }
    if raw.root != "rss" { result.notes.append("root element <\(raw.root ?? "none")>") }
    if let newURL = channel["itunes:new-feed-url"], FeedURLNormalizer.normalize(newURL) != feed.url {
        result.notes.append("itunes:new-feed-url points to \(URL(string: newURL)?.host ?? newURL) (unsupported)")
    }
    let podcastChapters = raw.items.filter(\.podcastChapters).count
    if podcastChapters > 0 { result.notes.append("podcast:chapters on \(podcastChapters) items (unsupported)") }
    if channel["itunes:author"] == nil, channel["author"] == nil, channel["managingeditor"] != nil {
        result.notes.append("author only in managingEditor")
    }

    let podcast: Podcast?
    switch RSSFeedParser().parse(data, requestedURL: feed.url, effectiveURL: feed.finalURL) {
    case .success(let value): podcast = value
    case .failure:
        podcast = nil
        result.error = "parse failed: " + failureReason(raw, bytes: data.count)
    }
    let episodes = podcast?.episodes ?? []
    let byGUID = Dictionary(episodes.map { ($0.guid, $0) }, uniquingKeysWith: { first, _ in first })
    let byEnclosure = Dictionary(episodes.map { ($0.enclosureURL.absoluteString, $0) }, uniquingKeysWith: { first, _ in first })

    result.counts["items"] = Count(raw: raw.items.count, parsed: episodes.count)
    result.counts["enclosures"] = Count(raw: raw.items.filter { $0.enclosure != nil }.count, parsed: episodes.count)
    for item in raw.items {
        guard let title = item.title, let enclosure = item.enclosureURL else { continue }
        let episode = byGUID[item.guid ?? enclosure] ?? byEnclosure[enclosure]
        result.count("playable", raw: true, parsed: episode != nil, sample: "missing: \(title)")
        guard podcast != nil else { continue }
        result.count("titles", raw: true, parsed: episode?.title == title, sample: "\(title) → \(episode?.title ?? "nil")")
        result.count("guids", raw: item.guid != nil, parsed: episode?.guid == item.guid, sample: "guid \(item.guid ?? "")")
        result.count("dates", raw: item.pubDate != nil, parsed: episode?.publicationDate != nil, sample: item.pubDate ?? "")
        result.count(
            "durations", raw: item.duration != nil, parsed: episode?.duration != nil,
            sample: "\(item.durationElement ?? ""): \(item.duration ?? "")"
        )
        result.count(
            "psc:chapters", raw: item.pscChapters > 0, parsed: episode?.chapters.isEmpty == false,
            sample: "\(item.pscChapters) chapters on \(title)"
        )
        // Description timestamps fill in when explicit chapters are dropped, so presence alone can hide a loss.
        result.count(
            "psc:chapter count", raw: item.pscChapters > 0, parsed: episode?.chapters.count == item.pscChapters,
            sample: "\(item.pscChapters) → \(episode?.chapters.count ?? 0) chapters on \(title)"
        )
        result.count(
            "episode notes", raw: item.notes.contains { !$0.hasSuffix(":0") }, parsed: episode?.description != nil,
            sample: "\(title): \(item.notes.joined(separator: ", "))"
        )
    }

    let channelAuthors = ["itunes:author", "author", "managingeditor"].filter { channel[$0] != nil }
    let channelArtwork = ["itunes:image", "image/url"].filter { channel[$0] != nil }
    let channelNotes = raw.channelNotes.filter { !$0.hasSuffix(":0") }
    result.count(
        "channel title", raw: channel["title"] != nil, parsed: podcast?.title == channel["title"],
        sample: "\(channel["title"] ?? "") → \(podcast?.title ?? "nil")"
    )
    result.count("channel author", raw: !channelAuthors.isEmpty, parsed: podcast?.author != nil, sample: channelAuthors.joined(separator: ", "))
    result.count(
        "channel artwork", raw: !channelArtwork.isEmpty, parsed: podcast?.artworkURL != nil,
        sample: channelArtwork.map { "\($0)=\(channel[$0] ?? "")" }.joined(separator: ", ")
    )
    result.count(
        "channel description", raw: !channelNotes.isEmpty, parsed: podcast?.description != nil,
        sample: raw.channelNotes.joined(separator: ", ")
    )
    return result
}

private func failureReason(_ raw: RawFeed, bytes: Int) -> String {
    var keys = Set<String>()
    let duplicates = raw.items.compactMap { item -> String? in
        guard item.title != nil, let enclosure = item.enclosureURL else { return nil }
        let key = item.guid ?? enclosure
        return keys.insert(key).inserted ? nil : key
    }
    if bytes > RSSFeedParser.maximumFeedByteCount { return "larger than 20 MiB (\(bytes / 1_048_576) MiB)" }
    if let error = raw.error { return "XML error \(error)" }
    if let duplicate = duplicates.first { return "\(duplicates.count) duplicate GUIDs, e.g. \(duplicate.prefix(80))" }
    if raw.items.count > RSSFeedParser.maximumEpisodeCount { return "more than 10,000 items" }
    if raw.root != "rss" || raw.channel["title"] == nil { return "no rss/channel/title (root <\(raw.root ?? "none")>)" }
    return "unknown"
}

private func findRegressions(from previous: [FeedResult], to current: [FeedResult]) -> [String] {
    let before = Dictionary(previous.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
    return current.flatMap { feed -> [String] in
        guard let old = before[feed.url], old.rawFile != nil, feed.rawFile != nil else { return [] }
        let name = "\(feed.host) \(feed.title ?? "")"
        var lines = feed.counts.keys.sorted().compactMap { metric -> String? in
            guard let now = feed.counts[metric], let then = old.counts[metric],
                  now.parsed < then.parsed, now.raw >= then.raw else { return nil }
            return "\(name): \(metric) parsed \(then.parsed) → \(now.parsed) while raw \(then.raw) → \(now.raw)"
        }
        if let error = feed.error, old.error == nil {
            lines.append("\(name): \(error)")
        }
        return lines
    }
}

private func latestSummary(in directory: URL) throws -> [FeedResult]? {
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard let file = files.last else { return nil }
    return try? JSONDecoder().decode([FeedResult].self, from: Data(contentsOf: file))
}

private func printReport(_ results: [FeedResult]) {
    func cell(_ value: String, _ width: Int) -> String {
        String(value.prefix(width)).padding(toLength: width, withPad: " ", startingAt: 0)
    }
    let fetched = results.filter { $0.rawFile != nil }
    print("\nFetched \(fetched.count)/\(results.count) feeds; \(results.count - fetched.count) failed to fetch")
    for feed in results where feed.rawFile == nil {
        print("  \(cell(feed.source, 12)) \(cell(feed.host, 30)) \(feed.error ?? "")")
    }

    print("\nFeeds where raw and parsed disagree (raw/parsed):")
    print("\(cell("source", 12)) \(cell("host", 30)) \(cell("title", 32)) mismatches")
    for feed in fetched where !feed.mismatches.isEmpty || feed.error != nil {
        let counts = feed.mismatches.map { "\($0) \(feed.counts[$0]!.raw)/\(feed.counts[$0]!.parsed)" }
        print("\(cell(feed.source, 12)) \(cell(feed.host, 30)) \(cell(feed.title ?? "?", 32)) \(counts.joined(separator: ", "))")
        if let error = feed.error { print("    ! \(error)") }
        for metric in feed.mismatches {
            for sample in feed.samples[metric, default: []].prefix(2) {
                print("    \(metric): \(sample)")
            }
        }
    }
    print("\nNotes (not compared):")
    for feed in fetched where !feed.notes.isEmpty {
        print("  \(cell(feed.host, 30)) \(cell(feed.title ?? "?", 32)) \(feed.notes.joined(separator: "; "))")
    }
}

// MARK: - Raw XML

/// What the XML itself declares, read leniently: any `item`, any prefix for `duration`, child text included.
private final class RawFeed: NSObject, XMLParserDelegate {
    struct Item {
        var title: String?
        var guid: String?
        var enclosure: String?
        var pubDate: String?
        var duration: String?
        var durationElement: String?
        var pscChapters = 0
        var podcastChapters = false
        var notes: [String] = []

        /// The enclosure as the parser would key it: absolute string of a URL with a scheme.
        var enclosureURL: String? {
            guard let url = enclosure.flatMap(URL.init(string:)), url.scheme != nil else { return nil }
            return url.absoluteString
        }
    }

    private(set) var root: String?
    private(set) var channel: [String: String] = [:]
    private(set) var channelNotes: [String] = []
    private(set) var items: [Item] = []
    private(set) var error: String?
    private var path: [String] = []
    private var texts: [String] = []
    private var item: Item?

    init(_ data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        if !parser.parse(), error == nil {
            error = parser.parserError.map { "\($0.localizedDescription)" } ?? "unknown"
        }
    }

    private var parent: String? { path.count > 1 ? path[path.count - 2] : nil }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = (qName ?? elementName).lowercased()
        path.append(name)
        texts.append("")
        if path.count == 1 { root = name }
        switch (parent, name) {
        case (_, "item"): item = Item()
        case ("item", "enclosure"): item?.enclosure = attributeDict["url"]?.nonEmpty
        case ("item", "podcast:chapters"): item?.podcastChapters = true
        case (_, "psc:chapter") where item != nil: item?.pscChapters += 1
        case ("channel", "itunes:image"): channel["itunes:image"] = channel["itunes:image"] ?? attributeDict["href"]?.nonEmpty
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        texts[texts.count - 1] += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        texts[texts.count - 1] += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        error = "line \(parser.lineNumber): \(parseError.localizedDescription)"
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let full = texts.removeLast()
        if !texts.isEmpty { texts[texts.count - 1] += full }
        let text = full.nonEmpty
        let name = path.last ?? ""
        switch (parent, name) {
        case ("item", "title"): item?.title = text
        case ("item", "guid"): item?.guid = text
        case ("item", "pubdate"): item?.pubDate = text
        case ("item", "description"), ("item", "itunes:summary"), ("item", "content:encoded"):
            item?.notes.append("\(name):\(text?.count ?? 0)")
        case ("item", _) where name.hasSuffix(":duration") && text != nil:
            item?.duration = text
            item?.durationElement = name
        case (_, "item"):
            if let item { items.append(item) }
            item = nil
        case ("channel", "description"), ("channel", "itunes:summary"):
            channelNotes.append("\(name):\(text?.count ?? 0)")
            channel[name] = channel[name] ?? text
        case ("channel", _) where item == nil:
            channel[name] = channel[name] ?? text
        case ("image", "url") where path.dropLast(2).last == "channel":
            channel["image/url"] = channel["image/url"] ?? text
        default: break
        }
        path.removeLast()
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
