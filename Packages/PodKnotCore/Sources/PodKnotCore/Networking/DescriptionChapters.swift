import Foundation

/// Finds chapter lists that shows paste into episode notes ("00:00 Intro",
/// "(1:02:03) Topic", "Topic [12:30];", several entries on one line, …) and
/// returns them as chapters together with the notes minus those lists, so the
/// same text is never shown twice.
///
/// Rules were tuned against the notes of a few hundred popular feeds:
/// - a block is consecutive lines that are made entirely of entries; short
///   lines between entries (nested show-note links) are bridged but kept;
/// - a list may also start mid-paragraph right after prose, but only when it
///   starts near zero or follows a heading such as "Timestamps:";
/// - at least three entries (two after a chapter heading), and at least 75% of
///   them must be in increasing order; out-of-order typos are dropped;
/// - title-first entries ("Topic - 12:34") must each sit on their own line,
///   since a single line of them is usually prose, and entries with only a
///   space before the time ("Matthew 5:13") need a chapter heading above them.
public enum DescriptionChapters {
    public struct Extraction: Equatable, Sendable {
        public let chapters: [Chapter]
        /// The notes without the chapter lists, or nil when nothing else remains.
        public let notes: String?
    }

    public static func extract(from notes: String, duration: TimeInterval? = nil) -> Extraction {
        let unchanged = Extraction(chapters: [], notes: notes.nonEmptyNotes)
        guard mightContainChapters(notes) else { return unchanged }

        var (texts, delimiters) = segments(of: notes)
        var prefixes = [Int: String]()
        let plains = texts.map(plain)
        for index in texts.indices where !plains[index].isEmpty && parseLine(plains[index]) == nil {
            let next = plains[(index + 1)...].first { !$0.isEmpty }
            if let (prefix, tail) = splitTail(texts[index], nextIsEntries: next.flatMap(parseLine) != nil) {
                prefixes[index] = prefix
                texts[index] = tail
            }
        }

        let lines = texts.map { text -> Line in
            let plain = plain(text)
            return Line(plain: plain, entries: plain.isEmpty ? nil : parseLine(plain))
        }

        var blocks = [(range: ClosedRange<Int>, heading: Int?, chapters: [Chapter])]()
        for range in runs(in: lines) {
            let heading = headingIndex(before: range.lowerBound, in: lines)
            guard let chapters = validatedChapters(
                in: range, lines: lines, heading: heading.map { lines[$0].plain }, duration: duration
            ) else {
                continue
            }
            blocks.append((range, heading, chapters))
        }
        guard !blocks.isEmpty else { return unchanged }

        var removed = Set<Int>()
        for block in blocks {
            removed.formUnion(block.range.filter { lines[$0].entries != nil })
            if let heading = block.heading {
                removed.insert(heading)
            }
        }

        var output = ""
        for index in texts.indices {
            output += removed.contains(index) ? prefixes[index] ?? "" : texts[index]
            if index < delimiters.count {
                output += delimiters[index]
            }
        }
        let chapters = blocks.max { $0.chapters.count < $1.chapters.count }?.chapters ?? []
        return Extraction(chapters: chapters, notes: cleanUp(output).nonEmptyNotes)
    }
}

// MARK: - Lines

private extension DescriptionChapters {
    enum Order {
        case timeFirst
        case titleFirst
    }

    struct ParsedLine {
        let order: Order
        let entries: [(start: TimeInterval, title: String)]
        /// Title-first entries with nothing but spaces before the time.
        var bareCount = 0
    }

    struct Line {
        let plain: String
        let entries: ParsedLine?
    }

    static let minimumEntries = 3
    static let maximumBridgedLines = 4
    static let maximumBridgedLineLength = 120
    static let maximumTitleLength = 300
    static let maximumTailAttempts = 4

    static func mightContainChapters(_ notes: String) -> Bool {
        tokenPattern.numberOfMatches(in: notes, range: NSRange(notes.startIndex..., in: notes)) >= 2
    }

    /// Splits HTML at block-level boundaries. `texts` has one more element than
    /// `delimiters`, and interleaving them reproduces the input exactly.
    static func segments(of notes: String) -> (texts: [String], delimiters: [String]) {
        let source = notes as NSString
        var texts = [String]()
        var delimiters = [String]()
        var location = 0
        for match in boundaryPattern.matches(in: notes, range: NSRange(location: 0, length: source.length)) {
            texts.append(source.substring(with: NSRange(location: location, length: match.range.location - location)))
            delimiters.append(source.substring(with: match.range))
            location = match.range.location + match.range.length
        }
        texts.append(source.substring(from: location))
        return (texts, delimiters)
    }

    static func plain(_ fragment: String) -> String {
        let withoutTags = fragment.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return decodeEntities(withoutTags)
            .replacingOccurrences(of: "\u{A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseLine(_ text: String) -> ParsedLine? {
        let source = text as NSString
        let tokens = tokenPattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard let first = tokens.first, let last = tokens.last else { return nil }
        let lead = leaderPattern.firstMatch(in: text, range: NSRange(location: 0, length: source.length))?
            .range.length ?? 0

        if first.range.location == lead {
            var entries = [(start: TimeInterval, title: String)]()
            for (offset, token) in tokens.enumerated() {
                guard let start = seconds(source.substring(with: token.range(at: 1))) else { return nil }
                let end = offset + 1 < tokens.count ? tokens[offset + 1].range.location : source.length
                let titleStart = token.range.location + token.range.length
                let raw = source.substring(with: NSRange(location: titleStart, length: end - titleStart))
                let title = raw.replacingOccurrences(of: #"^[\s\-–—:|.)\]]*"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                // "00:00 – 00:34 – Intro" is a range: an empty title means the next time is its end.
                if let previous = entries.last, previous.title.isEmpty {
                    entries[entries.count - 1].title = title
                } else {
                    entries.append((start, title))
                }
            }
            guard entries.allSatisfy({ !$0.title.isEmpty }) else { return nil }
            return ParsedLine(order: .timeFirst, entries: entries)
        }

        // Title-first: "Topic - 12:34", "Topic [3:30];", or "A (1:00), B (2:00)" on one line.
        let trailing = source.substring(from: last.range.location + last.range.length)
        guard trailing.range(of: #"^[\s.)\];,]*(?:and)?[\s.]*$"#, options: .regularExpression) != nil else {
            return nil
        }
        var entries = [(start: TimeInterval, title: String)]()
        var bareCount = 0
        var begin = lead
        for token in tokens {
            let between = source.substring(with: NSRange(location: begin, length: token.range.location - begin))
            begin = token.range.location + token.range.length
            // "(00:14:48-00:38:16)": the second time ends the previous range.
            if !entries.isEmpty,
               between.range(of: #"^[\s\-–—]*(?:to)?[\s\-–—]*$"#, options: .regularExpression) != nil {
                continue
            }
            let wrapped = "([".contains(source.substring(with: NSRange(location: token.range.location, length: 1)))
            if !wrapped, between.range(of: #"[:\-–—|]\s*$"#, options: .regularExpression) == nil {
                bareCount += 1
            }
            let title = between
                .replacingOccurrences(of: #"[\s\-–—:|(\[]+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^[\s,;.\-–—•*·|)\]]+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= maximumTitleLength,
                  let start = seconds(source.substring(with: token.range(at: 1)))
            else {
                return nil
            }
            entries.append((start, title))
        }
        return ParsedLine(order: .titleFirst, entries: entries, bareCount: bareCount)
    }

    static func seconds(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard let last = parts.last, last < 60 else { return nil }
        return TimeInterval(parts.reduce(0) { $0 * 60 + $1 })
    }

    /// A chapter list glued to the end of a paragraph ("…our site.00:00 Intro 04:10 Guest").
    static func splitTail(_ fragment: String, nextIsEntries: Bool) -> (prefix: String, tail: String)? {
        let source = fragment as NSString
        let tokens = tokenPattern.matches(in: fragment, range: NSRange(location: 0, length: source.length))
        // Only the first few times can open a list; bounding this keeps long prose linear.
        for token in tokens.prefix(maximumTailAttempts) where token.range.location > 0 {
            let tail = source.substring(from: token.range.location)
            guard let parsed = parseLine(plain(tail)), parsed.order == .timeFirst,
                  let first = parsed.entries.first
            else {
                continue
            }
            var prefix = source.substring(to: token.range.location)
                .replacingOccurrences(of: #"(?:<(?:a|strong|b|span|em|i)\b[^>]*>\s*)+$"#,
                                      with: "", options: [.regularExpression, .caseInsensitive])
            let prefixRange = NSRange(location: 0, length: (prefix as NSString).length)
            let headed = trailingHeadingPattern.firstMatch(in: prefix, range: prefixRange) != nil
            guard first.start <= 60 || headed else { continue }
            guard parsed.entries.count >= minimumEntries || (nextIsEntries && !parsed.entries.isEmpty) else {
                return nil
            }
            if headed {
                prefix = trailingHeadingPattern.stringByReplacingMatches(
                    in: prefix, range: prefixRange, withTemplate: ""
                )
            }
            return (prefix, tail)
        }
        return nil
    }
}

// MARK: - Blocks

private extension DescriptionChapters {
    static func runs(in lines: [Line]) -> [ClosedRange<Int>] {
        var runs = [ClosedRange<Int>]()
        var current: ClosedRange<Int>?
        var bridged = 0
        for (index, line) in lines.enumerated() {
            if line.entries != nil {
                current = current.map { $0.lowerBound...index } ?? index...index
                bridged = 0
            } else if line.plain.isEmpty {
                continue
            } else if current != nil, bridged < maximumBridgedLines,
                      line.plain.count <= maximumBridgedLineLength, !isNamedHeading(line.plain) {
                // Nested show-note links under a chapter; bridge them but keep them.
                bridged += 1
            } else {
                if let current { runs.append(current) }
                current = nil
                bridged = 0
            }
        }
        if let current { runs.append(current) }
        return runs
    }

    static func validatedChapters(
        in range: ClosedRange<Int>,
        lines: [Line],
        heading: String?,
        duration: TimeInterval?
    ) -> [Chapter]? {
        let parsed = range.compactMap { lines[$0].entries }
        let orders = Set(parsed.map(\.order))
        guard orders.count == 1 else { return nil }
        if orders == [.titleFirst], parsed.count < minimumEntries { return nil }

        let entries = parsed.flatMap(\.entries)
        let bare = parsed.reduce(0) { $0 + $1.bareCount }
        if bare * 2 > entries.count, !(heading.map(isNamedHeading) ?? false) { return nil }
        let ordered = longestIncreasingRun(entries)
        let minimum = heading == nil ? minimumEntries : 2
        guard ordered.count >= minimum, Double(ordered.count) >= 0.75 * Double(entries.count) else {
            return nil
        }
        return ordered
            .filter { entry in duration.map { entry.start < $0 } ?? true }
            .map { Chapter(title: $0.title, startTime: $0.start) }
    }

    /// Keeps the longest strictly increasing sequence of starts, which drops
    /// duplicate times and the occasional out-of-order typo.
    static func longestIncreasingRun(
        _ entries: [(start: TimeInterval, title: String)]
    ) -> [(start: TimeInterval, title: String)] {
        guard !entries.isEmpty else { return [] }
        var length = Array(repeating: 1, count: entries.count)
        var previous = Array(repeating: -1, count: entries.count)
        for index in entries.indices {
            for earlier in 0..<index
            where entries[earlier].start < entries[index].start && length[earlier] + 1 > length[index] {
                length[index] = length[earlier] + 1
                previous[index] = earlier
            }
        }
        var index = length.indices.max { length[$0] < length[$1] } ?? 0
        var result = [(start: TimeInterval, title: String)]()
        while index >= 0 {
            result.append(entries[index])
            index = previous[index]
        }
        return result.reversed()
    }

    static func headingIndex(before start: Int, in lines: [Line]) -> Int? {
        guard let index = lines[..<start].lastIndex(where: { !$0.plain.isEmpty }),
              lines[index].entries == nil
        else {
            return nil
        }
        let text = lines[index].plain
        let introducesList = text.hasSuffix(":") && text.count <= 100
        return isNamedHeading(text) || introducesList ? index : nil
    }

    static func isNamedHeading(_ text: String) -> Bool {
        text.count <= 60 && headingPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func cleanUp(_ html: String) -> String {
        var result = html
        var previous = ""
        while previous != result {
            previous = result
            result = emptyElementPattern.stringByReplacingMatches(
                in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: ""
            )
        }
        return result
            .replacingOccurrences(of: #"(?:\s*<br\s*/?>\s*){3,}"#, with: "<br><br>",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"^(?:\s|<br\s*/?>)+|(?:\s|<br\s*/?>)+$"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
    }

    static func decodeEntities(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var result = RSSFeedText.decodeHTMLEntities(value)
        for (entity, character) in namedEntities {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        let numeric = numericEntityPattern.matches(in: result, range: NSRange(result.startIndex..., in: result))
        for match in numeric.reversed() {
            guard let range = Range(match.range, in: result),
                  let digitsRange = Range(match.range(at: 1), in: result)
            else {
                continue
            }
            let digits = result[digitsRange]
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16)
                : UInt32(digits)
            if let value, let scalar = Unicode.Scalar(value) {
                result.replaceSubrange(range, with: String(Character(scalar)))
            }
        }
        return result
    }
}

// MARK: - Patterns

private extension DescriptionChapters {
    static let namedEntities = [
        ("&mdash;", "—"), ("&ndash;", "–"), ("&rsquo;", "’"), ("&lsquo;", "‘"),
        ("&rdquo;", "”"), ("&ldquo;", "“"), ("&hellip;", "…"), ("&bull;", "•"),
        ("&zwj;", "\u{200D}"), ("&zwnj;", "\u{200C}"), ("&eacute;", "é"), ("&trade;", "™"),
    ]

    static let boundaryPattern = regex(
        #"<br\s*/?>|</?(?:p|div|li|ul|ol|h[1-6]|blockquote|section)\b[^>]*>|\n"#, caseInsensitive: true
    )

    /// A timestamp, optionally in () or [], that is not part of a longer number or a clock time.
    static let tokenPattern = regex(
        #"(?<![\d:])[(\[]?((?:\d{1,2}:)?\d{1,2}:\d{2})[)\]]?(?![\d:])"#
            + #"(?!\s*(?:[ap]\.?m\b|[AP]\.?M\b|ET\b|PT\b|CT\b|EST|PST|GMT|BST))"#
    )

    static let leaderPattern = regex(#"^[\s\-–—•*·▶►>|#]*"#)

    /// Lines that open with a chapter-list name: "Timestamps:", "⏱️ CHAPTERS", "In this episode, … will discuss:".
    static let headingPattern = regex(
        #"^[^\p{L}\p{N}]*(?:(?:youtube|podcast|episode|video|full)\s+)?(?:time\s?stamps?|time\s?codes?|chapters?|outline"#
            + #"|index|agenda|highlights|episode\s+(?:guide|breakdown)|contents|topics|what (?:we|i) (?:discuss|cover)"#
            + #"|in this episode|show notes|jump to|running order|skip ahead)\b"#,
        caseInsensitive: true
    )

    /// "Timestamps:", "-- 🕐 TIMESTAMPS 🕐 --" or "Timestamps (Chapters)" right before a glued list.
    static let trailingHeadingPattern = regex(
        #"(?:[\s\-–—|•*#:]|&nbsp;|[\x{1F000}-\x{1FFFF}\x{2190}-\x{27BF}\x{FE0F}])*"#
            + #"\b(?:youtube\s+)?(?:time\s?stamps?|time\s?codes?|chapters?|outline|agenda|index)\b"#
            + #"(?:\s*\([^)]*\))?(?:[^\w<>]|</?[a-z]+[^>]*>)*$"#,
        caseInsensitive: true
    )

    static let emptyElementPattern = regex(
        #"<(p|div|li|ul|ol|strong|b|em|i|span|h[1-6])\b[^>]*>(?:\s|&nbsp;|<br\s*/?>)*</\1>"#,
        caseInsensitive: true
    )

    static let numericEntityPattern = regex(#"&#([xX]?[0-9a-fA-F]+);"#)

    static func regex(_ pattern: String, caseInsensitive: Bool = false) -> NSRegularExpression {
        // Patterns are literals covered by tests; a typo should fail loudly.
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }
}

private extension String {
    var nonEmptyNotes: String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}
