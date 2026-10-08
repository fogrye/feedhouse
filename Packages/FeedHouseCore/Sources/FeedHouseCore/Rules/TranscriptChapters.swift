import Foundation

/// Finds where a transcript changes subject, so an episode without chapters can be given some (TextTiling).
/// The transcript is cut into blocks of about a minute; the caller turns each block into a vector (an embedding of
/// its text), and chapters start where the blocks before a gap stop resembling the blocks after it.
public enum TranscriptChapters {
    public static let blockDuration: TimeInterval = 60
    /// No chapter is shorter than this, the first and last included.
    public static let minimumChapterDuration: TimeInterval = 3 * 60
    /// How far a drop must stand out from the episode's usual drops, in robust standard deviations (median and
    /// median absolute deviation, so a few huge drops such as closing credits don't hide the rest). Tuned on four
    /// real transcripts, English and Ukrainian, whose embedding models differ in scale.
    public static let minimumSignificance = 2.0
    static let comparedBlocks = 3
    static let peakSearch = 4

    /// Joins paragraphs into blocks of about `blockDuration`, each starting where a paragraph starts.
    public static func blocks(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var blocks = [TranscriptSegment]()
        for paragraph in TranscriptParagraphs.group(segments) {
            if let open = blocks.last, paragraph.start - open.start < blockDuration {
                blocks[blocks.count - 1] = TranscriptSegment(
                    start: open.start, end: max(open.end, paragraph.end), text: open.text + " " + paragraph.text
                )
            } else {
                blocks.append(TranscriptSegment(start: paragraph.start, end: paragraph.end, text: paragraph.text))
            }
        }
        return blocks
    }

    /// The blocks, after the first, that start a chapter: drops in similarity between neighbouring blocks that
    /// stand out from the episode's usual drops, deepest first, keeping every chapter at least
    /// `minimumChapterDuration` long. How many depends only on the content, not on the episode's length; empty when
    /// no drop stands out.
    public static func boundaries(vectors: [[Double]], starts: [TimeInterval], duration: TimeInterval) -> [Int] {
        precondition(vectors.count == starts.count, "one start per vector")
        guard vectors.count > 1 else { return [] }

        // Similarity across each gap, between the blocks just before it and those just after.
        let similarities = (1..<vectors.count).map { gap in
            cosine(
                sum(vectors[max(0, gap - comparedBlocks)..<gap]),
                sum(vectors[gap..<min(vectors.count, gap + comparedBlocks)])
            )
        }
        // How far each gap dips below the highest similarity on either side of it.
        let depths = similarities.indices.map { index in
            let similarity = similarities[index]
            let left = similarities[..<index].suffix(peakSearch).max() ?? similarity
            let right = similarities[(index + 1)...].prefix(peakSearch).max() ?? similarity
            return (left - similarity) + (right - similarity)
        }
        let typical = median(depths)
        let spread = 1.4826 * median(depths.map { abs($0 - typical) })
        guard spread > 0 else { return [] }

        var chosen = [Int]()
        for index in depths.indices.sorted(by: { depths[$0] > depths[$1] }) {
            let block = index + 1
            let start = starts[block]
            guard (depths[index] - typical) / spread >= minimumSignificance,
                  start >= minimumChapterDuration, duration - start >= minimumChapterDuration,
                  chosen.allSatisfy({ abs(starts[$0] - start) >= minimumChapterDuration })
            else {
                continue
            }
            chosen.append(block)
        }
        return chosen.sorted()
    }

    /// The transcript as a cloud model reads it: one line per block, `[mm:ss] text`.
    public static func cloudPrompt(blocks: [TranscriptSegment]) -> String {
        blocks.map { block in
            let seconds = Int(block.start)
            return String(format: "[%02d:%02d] ", seconds / 60, seconds % 60) + block.text
        }.joined(separator: "\n")
    }

    /// Chapters from a cloud model's reply, `{"chapters":[{"start":seconds,"title":"…"}]}`, made to follow the same
    /// rules as those made on the device: the first starts at zero, every start lies inside the episode, and none
    /// is shorter than `minimumChapterDuration`. Nil when the reply isn't that JSON.
    public static func parseCloudChapters(_ reply: String, duration: TimeInterval) -> [Chapter]? {
        struct Reply: Decodable {
            struct Item: Decodable {
                let start: TimeInterval
                let title: String
            }
            let chapters: [Item]
        }
        // Models sometimes wrap JSON in a code fence or a sentence; read from the first brace to the last.
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let parsed = try? JSONDecoder().decode(Reply.self, from: Data(reply[open...close].utf8))
        else {
            return nil
        }
        var chapters = [Chapter]()
        for item in parsed.chapters.sorted(by: { $0.start < $1.start }) {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, item.start.isFinite, item.start < duration - minimumChapterDuration
                    || chapters.isEmpty
            else {
                continue
            }
            if chapters.isEmpty {
                chapters.append(Chapter(title: String(title.prefix(80)), startTime: 0))
            } else if item.start - chapters[chapters.count - 1].startTime >= minimumChapterDuration {
                chapters.append(Chapter(title: String(title.prefix(80)), startTime: item.start))
            }
        }
        // One chapter says nothing an episode without chapters doesn't.
        return chapters.count > 1 ? chapters : []
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func sum(_ vectors: ArraySlice<[Double]>) -> [Double] {
        guard var total = vectors.first else { return [] }
        for vector in vectors.dropFirst() {
            for index in total.indices where index < vector.count {
                total[index] += vector[index]
            }
        }
        return total
    }

    private static func cosine(_ lhs: [Double], _ rhs: [Double]) -> Double {
        var dot = 0.0, left = 0.0, right = 0.0
        for (a, b) in zip(lhs, rhs) {
            dot += a * b
            left += a * a
            right += b * b
        }
        return left > 0 && right > 0 ? dot / (left * right).squareRoot() : 0
    }
}
