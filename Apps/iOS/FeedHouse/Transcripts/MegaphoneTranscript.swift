import Foundation
import FeedHouseCore

extension TranscriptDocument {
    /// The same transcript with cues moved from the timeline of a Megaphone session's file to the ad-free one.
    /// A cue inside an inserted ad (the ad's own speech) is dropped; one that runs into an ad is cut at its edge.
    func onAdFreeTimeline(of map: MegaphoneAdMap) -> TranscriptDocument {
        let ads = map.insertedRanges
        let converted = segments.compactMap { segment -> TranscriptSegment? in
            if ads.contains(where: { $0.lowerBound <= segment.start && segment.end <= $0.upperBound }) { return nil }
            let start = map.adFreeTime(session: segment.start)
            let end = max(start, map.adFreeTime(session: segment.end))
            return TranscriptSegment(start: start, end: end, text: segment.text, speaker: segment.speaker)
        }
        return TranscriptDocument(source: source, language: language, segments: converted, createdAt: createdAt)
    }
}
