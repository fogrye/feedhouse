import Foundation

/// A publisher transcript declared by `<podcast:transcript>`.
public struct TranscriptLink: Codable, Hashable, Sendable {
    public let url: URL
    public let mimeType: String
    public let language: String?
    /// `captions` marks a transcript timed for captioning; nil for an ordinary transcript.
    public let rel: String?

    public init(url: URL, mimeType: String, language: String? = nil, rel: String? = nil) {
        self.url = url
        self.mimeType = mimeType
        self.language = language
        self.rel = rel
    }

    public var format: TranscriptFormat? {
        TranscriptFormat(mimeType: mimeType)
    }

    /// The timed transcript the app can read, preferring JSON, then WebVTT, then SRT.
    public static func preferred(in links: [TranscriptLink]) -> TranscriptLink? {
        links
            .compactMap { link in link.format.map { (link, $0) } }
            .min { $0.1.rawValue < $1.1.rawValue }?
            .0
    }
}

/// Timed transcript formats, ordered by preference. HTML and plain-text transcripts carry no timing and are skipped.
public enum TranscriptFormat: Int, Sendable {
    case json
    case webVTT
    case srt

    public init?(mimeType: String) {
        let type = mimeType.split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        switch type {
        case "application/json": self = .json
        case "text/vtt": self = .webVTT
        case "application/srt", "application/x-subrip", "text/srt": self = .srt
        default: return nil
        }
    }
}

public struct TranscriptSegment: Codable, Hashable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String
    public let speaker: String?

    public init(start: TimeInterval, end: TimeInterval, text: String, speaker: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }

    /// The speaker's name for display. Automatic diarization labels such as `SPEAKER_00` or `UNKNOWN` name no one,
    /// so they are hidden while still separating speaker turns into paragraphs.
    public var displaySpeaker: String? {
        guard let speaker else { return nil }
        let generic = speaker.range(of: #"^(speaker[ _-]?\d+|unknown)$"#, options: [.regularExpression, .caseInsensitive])
        return generic == nil ? speaker : nil
    }
}
