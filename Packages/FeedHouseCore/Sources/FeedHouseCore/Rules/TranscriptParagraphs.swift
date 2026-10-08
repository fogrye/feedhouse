import Foundation

/// Joins short caption cues into readable paragraphs. A paragraph ends when the speaker changes, when it has run
/// for `preferredDuration` and reached the end of a sentence, or when it reaches `maximumDuration` regardless.
public enum TranscriptParagraphs {
    public static let preferredDuration: TimeInterval = 6
    public static let maximumDuration: TimeInterval = 15

    /// Splits timed words into one segment per sentence, so an engine that reports long stretches of speech still
    /// yields short, seekable paragraphs. Sentences longer than `maximumDuration` break at the next word after it.
    public static func sentences(from words: [TranscriptSegment]) -> [TranscriptSegment] {
        var sentences = [TranscriptSegment]()
        var open: TranscriptSegment?
        for word in words {
            let joined = open.map {
                TranscriptSegment(start: $0.start, end: max($0.end, word.end), text: join($0.text, word.text), speaker: $0.speaker)
            } ?? word
            if endsSentence(word.text) || joined.end - joined.start >= maximumDuration {
                sentences.append(joined)
                open = nil
            } else {
                open = joined
            }
        }
        if let open { sentences.append(open) }
        return sentences.compactMap { sentence in
            let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil
                : TranscriptSegment(start: sentence.start, end: sentence.end, text: text, speaker: sentence.speaker)
        }
    }

    public static func group(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var paragraphs = [TranscriptSegment]()
        var current: TranscriptSegment?
        for segment in segments {
            guard let open = current else {
                current = segment
                continue
            }
            let duration = open.end - open.start
            let speakerChanged = segment.speaker != nil && segment.speaker != open.speaker
            let complete = duration >= maximumDuration
                || (duration >= preferredDuration && endsSentence(open.text))
            if speakerChanged || complete {
                paragraphs.append(open)
                current = segment
            } else {
                current = TranscriptSegment(
                    start: open.start,
                    end: max(open.end, segment.end),
                    text: join(open.text, segment.text),
                    speaker: open.speaker ?? segment.speaker
                )
            }
        }
        if let current { paragraphs.append(current) }
        return paragraphs
    }

    /// The index of the paragraph playing at `position`: the last one that has started.
    public static func activeIndex(in paragraphs: [TranscriptSegment], at position: TimeInterval) -> Int? {
        var low = 0
        var high = paragraphs.count
        while low < high {
            let middle = (low + high) / 2
            if paragraphs[middle].start <= position {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low == 0 ? nil : low - 1
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".!?…。！？\"”’)".contains(last)
    }

    /// Scripts written without spaces between words join directly. Words that already carry their own spacing
    /// (as speech-engine runs do) are joined as given.
    private static func join(_ lhs: String, _ rhs: String) -> String {
        if lhs.last?.isWhitespace == true || rhs.first?.isWhitespace == true { return lhs + rhs }
        guard let end = lhs.unicodeScalars.last, let start = rhs.unicodeScalars.first else { return lhs + rhs }
        return isUnspaced(end) || isUnspaced(start) ? lhs + rhs : lhs + " " + rhs
    }

    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x0E00...0x0E7F:
            return true
        default:
            return false
        }
    }
}
