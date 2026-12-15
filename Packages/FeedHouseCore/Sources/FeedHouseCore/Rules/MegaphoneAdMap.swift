import Foundation

/// The parsed `x-megaphone-payload-2` header: `<slot>,<slot>,...@<episode guid>#<bitrate bps>#<ID3 bytes>`.
/// A slot is `<ad id>#<end>#<pre|mid|post>#<index>#<start>#<creative id>#<flag>#<flag>`.
struct MegaphonePayload: Equatable {
    /// Inserted audio, half-open session byte range [start, end) (the header's end is inclusive).
    struct Slot: Equatable {
        let start: Int64
        let end: Int64
    }

    let slots: [Slot]
    let guid: String
    let bitrate: Int?
    let id3Size: Int64

    /// nil when the value does not look like the format above.
    init?(parsing value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.firstIndex(of: "@") else { return nil }
        let body = trimmed[..<at]
        let trailer = trimmed[trimmed.index(after: at)...].split(separator: "#", omittingEmptySubsequences: false)
        var bitrate: Int?
        var id3Size: Int64 = 0
        if trailer.count > 1, !trailer[1].isEmpty {
            guard let parsed = Int(trailer[1]) else { return nil }
            bitrate = parsed
        }
        if trailer.count > 2, !trailer[2].isEmpty {
            guard let parsed = Int64(trailer[2]) else { return nil }
            id3Size = parsed
        }
        var slots: [Slot] = []
        for entry in body.split(separator: ",") {
            let fields = entry.split(separator: "#", omittingEmptySubsequences: false)
            guard fields.count >= 5,
                  let start = Int64(fields[4]),
                  let lastByte = Int64(fields[1]),
                  lastByte < Int64.max
            else { return nil }
            slots.append(Slot(start: start, end: lastByte + 1))
        }
        if let bitrate, bitrate <= 0 { return nil }
        if id3Size < 0 { return nil }
        self.slots = slots
        self.guid = trailer.first.map(String.init) ?? ""
        self.bitrate = bitrate
        self.id3Size = id3Size
    }

    /// Complement of the slots within [0, contentLength): the episode audio, in order.
    /// Slots are clamped to the file, empty ones dropped, overlapping or adjacent ones merged.
    func episodeSpans(contentLength: Int64) -> [MegaphoneAdMap.Span] {
        var cuts: [(start: Int64, end: Int64)] = []
        for slot in slots.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            let start = max(slot.start, 0)
            let end = min(slot.end, contentLength)
            if end <= start { continue }
            if let last = cuts.last, start <= last.end {
                cuts[cuts.count - 1].end = max(last.end, end)
            } else {
                cuts.append((start, end))
            }
        }
        var spans: [MegaphoneAdMap.Span] = []
        var position: Int64 = 0
        for cut in cuts {
            if cut.start > position { spans.append(.init(start: position, end: cut.start)) }
            position = cut.end
        }
        if position < contentLength { spans.append(.init(start: position, end: contentLength)) }
        return spans
    }
}

/// Maps between a Megaphone session file's timeline (with the ads inserted for that listener) and the
/// ad-free timeline (the episode alone, identical across sessions). Times assume constant bitrate;
/// time 0 is the first audio byte after the ID3 tag.
public struct MegaphoneAdMap: Codable, Equatable, Hashable, Sendable {
    public struct Span: Codable, Equatable, Hashable, Sendable {
        public let start: Int64
        public let end: Int64

        public init(start: Int64, end: Int64) {
            self.start = start
            self.end = end
        }

        var size: Int64 { end - start }
    }

    /// Episode (non-ad) spans of the session file, half-open session bytes, sorted.
    public let spans: [Span]
    /// Bits per second (> 0).
    public let bitrate: Int
    /// ID3 tag bytes at the start of the session file.
    public let sessionID3Size: Int64
    /// Session file size.
    public let contentLength: Int64

    /// nil: unparseable, no bitrate, or no episode audio bytes.
    public init?(payload: String, contentLength: Int64) {
        guard let parsed = MegaphonePayload(parsing: payload), let bitrate = parsed.bitrate else { return nil }
        let spans = parsed.episodeSpans(contentLength: contentLength)
        let map = MegaphoneAdMap(spans: spans, bitrate: bitrate, sessionID3Size: parsed.id3Size,
                                 contentLength: contentLength)
        guard map.adFreeSize - map.adFreeID3Size > 0 else { return nil }
        self = map
    }

    private init(spans: [Span], bitrate: Int, sessionID3Size: Int64, contentLength: Int64) {
        self.spans = spans
        self.bitrate = bitrate
        self.sessionID3Size = sessionID3Size
        self.contentLength = contentLength
    }

    /// Bytes of the ad-free file: the spans concatenated.
    public var adFreeSize: Int64 { spans.reduce(0) { $0 + $1.size } }

    /// The ID3 tag lives in the ad-free file only when the first span starts at 0.
    private var adFreeID3Size: Int64 { spans.first?.start == 0 ? sessionID3Size : 0 }

    public var adFreeDuration: TimeInterval { seconds(max(adFreeSize - adFreeID3Size, 0)) }

    public var sessionDuration: TimeInterval { seconds(max(contentLength - sessionID3Size, 0)) }

    /// Ad-free seconds -> session seconds.
    public func sessionTime(adFree: TimeInterval) -> TimeInterval {
        let offset = byteOffset(adFree) + adFreeID3Size
        return seconds(max(sessionOffset(adFreeOffset: offset) - sessionID3Size, 0))
    }

    /// Session seconds -> ad-free seconds; a time inside an inserted ad snaps to that ad's end.
    public func adFreeTime(session: TimeInterval) -> TimeInterval {
        let offset = byteOffset(session) + sessionID3Size
        return seconds(max(adFreeOffset(sessionOffset: offset) - adFreeID3Size, 0))
    }

    /// Inserted audio as session-second ranges [start, end), sorted, merged, non-empty.
    public var insertedRanges: [Range<TimeInterval>] {
        var gaps: [(Int64, Int64)] = []
        var position: Int64 = 0
        for span in spans {
            if span.start > position { gaps.append((position, span.start)) }
            position = span.end
        }
        if position < contentLength { gaps.append((position, contentLength)) }
        return gaps.compactMap { start, end in
            let lower = seconds(max(start - sessionID3Size, 0))
            let upper = seconds(max(end - sessionID3Size, 0))
            return lower < upper ? lower..<upper : nil
        }
    }

    private func seconds(_ bytes: Int64) -> TimeInterval {
        TimeInterval(bytes) * 8 / TimeInterval(bitrate)
    }

    private func byteOffset(_ seconds: TimeInterval) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64((seconds * TimeInterval(bitrate) / 8).rounded(.toNearestOrEven))
    }

    /// Ad-free byte offset (0...size) -> session byte offset.
    private func sessionOffset(adFreeOffset offset: Int64) -> Int64 {
        var start: Int64 = 0
        for span in spans {
            if offset < start + span.size { return span.start + offset - start }
            start += span.size
        }
        return spans.last?.end ?? 0
    }

    /// Session byte offset -> ad-free byte offset; inside an inserted slot it snaps to where the slot ends.
    private func adFreeOffset(sessionOffset offset: Int64) -> Int64 {
        var start: Int64 = 0
        for span in spans {
            if offset < span.start { return start }
            if offset < span.end { return start + offset - span.start }
            start += span.size
        }
        return start
    }
}

/// A resolved listener session: the URL whose audio has the ads of `map` inserted.
public struct MegaphoneSession: Codable, Equatable, Hashable, Sendable {
    public let sessionURL: URL
    public let map: MegaphoneAdMap

    public init(sessionURL: URL, map: MegaphoneAdMap) {
        self.sessionURL = sessionURL
        self.map = map
    }
}
