import Foundation

/// What a published section of an episode is.
public enum ListeningSegmentKind: String, Codable, Sendable, CaseIterable {
    case hostReadAd, selfPromotion, intro, outro
}

/// A section of an episode's ad-free timeline, as published by the FeedHouse proxy.
public struct ListeningSegment: Codable, Equatable, Hashable, Sendable {
    /// Seconds on the ad-free timeline; `end > start`.
    public let start: TimeInterval
    public let end: TimeInterval
    public let kind: ListeningSegmentKind
    public let confidence: Double

    public init(start: TimeInterval, end: TimeInterval, kind: ListeningSegmentKind, confidence: Double) {
        self.start = start
        self.end = end
        self.kind = kind
        self.confidence = confidence
    }
}

public enum ListeningSegmentsParser {
    private struct Document: Decodable {
        let segments: [Entry]
    }

    private struct Entry: Decodable {
        let start: Double?
        let end: Double?
        let kind: String?
        let confidence: Double?
    }

    /// The valid segments, sorted by start; entries with an unknown kind or an empty, negative or non-finite range
    /// are dropped. Nil when `data` isn't the segments JSON.
    public static func parse(_ data: Data) -> [ListeningSegment]? {
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else { return nil }
        return document.segments.compactMap { entry -> ListeningSegment? in
            guard let start = entry.start, let end = entry.end,
                  start.isFinite, end.isFinite, start >= 0, end > start,
                  let kind = entry.kind.flatMap(ListeningSegmentKind.init(rawValue:)) else { return nil }
            let confidence = entry.confidence.flatMap { $0.isFinite ? $0 : nil } ?? 1
            return ListeningSegment(start: start, end: end, kind: kind, confidence: confidence)
        }
        .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }
}
