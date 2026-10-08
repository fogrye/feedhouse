import Foundation

/// Reads publisher transcripts in the timed formats of the Podcasting 2.0 transcript specification.
public enum TranscriptParser {
    static let maximumByteCount = 10 * 1_024 * 1_024

    /// The transcript's segments in time order, or nil when the data isn't a readable transcript.
    public static func parse(_ data: Data, format: TranscriptFormat) -> [TranscriptSegment]? {
        guard data.count <= maximumByteCount else { return nil }
        let segments: [TranscriptSegment]?
        switch format {
        case .json:
            segments = parseJSON(data)
        case .webVTT, .srt:
            segments = String(data: data, encoding: .utf8).map(parseCues)
        }
        guard let segments, !segments.isEmpty else { return nil }
        return segments.sorted { $0.start < $1.start }
    }

    private struct JSONTranscript: Decodable {
        struct Segment: Decodable {
            let speaker: String?
            let startTime: Double?
            let endTime: Double?
            let body: String?
        }

        let segments: [Segment]
    }

    private static func parseJSON(_ data: Data) -> [TranscriptSegment]? {
        guard let transcript = try? JSONDecoder().decode(JSONTranscript.self, from: data) else { return nil }
        return transcript.segments.compactMap { segment in
            guard let start = segment.startTime, start.isFinite, start >= 0,
                  let text = segment.body.map(clean), !text.isEmpty
            else {
                return nil
            }
            let end = segment.endTime.flatMap { $0.isFinite && $0 >= start ? $0 : nil } ?? start
            return TranscriptSegment(start: start, end: end, text: text, speaker: segment.speaker.map(clean)?.nonEmpty)
        }
    }

    /// WebVTT and SRT share cue blocks: an optional identifier, a `start --> end` line, then text lines.
    private static func parseCues(_ text: String) -> [TranscriptSegment] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var segments = [TranscriptSegment]()
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard line.contains("-->"), let timing = cueTiming(line) else { continue }
            var body = [String]()
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index])
                index += 1
            }
            let (speaker, cueText) = voice(in: body.joined(separator: " "))
            let cleaned = clean(cueText)
            guard !cleaned.isEmpty else { continue }
            segments.append(TranscriptSegment(start: timing.start, end: timing.end, text: cleaned, speaker: speaker))
        }
        return segments
    }

    private static func cueTiming(_ line: String) -> (start: TimeInterval, end: TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = timestamp(parts[0]),
              let endToken = parts[1].split(whereSeparator: \.isWhitespace).first,
              let end = timestamp(String(endToken)),
              end >= start
        else {
            return nil
        }
        return (start, end)
    }

    /// `hh:mm:ss.ttt`, `mm:ss.ttt`, or SRT's `hh:mm:ss,ttt`.
    static func timestamp(_ value: String) -> TimeInterval? {
        let fields = value.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: ":")
        guard (2...3).contains(fields.count) else { return nil }
        var seconds = 0.0
        for field in fields {
            guard let number = Double(field), number.isFinite, number >= 0 else { return nil }
            seconds = seconds * 60 + number
        }
        return seconds
    }

    /// Splits a WebVTT `<v Speaker>` voice span from its text.
    private static func voice(in text: String) -> (speaker: String?, text: String) {
        guard let open = text.range(of: "<v"),
              let close = text.range(of: ">", range: open.upperBound..<text.endIndex)
        else {
            return (nil, text)
        }
        let annotation = text[open.upperBound..<close.lowerBound]
            .drop { $0 == "." || !$0.isWhitespace }
            .trimmingCharacters(in: .whitespaces)
        return (annotation.nonEmpty, String(text[close.upperBound...]))
    }

    private static func clean(_ text: String) -> String {
        let withoutTags = text.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        return RSSFeedText.decodeHTMLEntities(withoutTags)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
