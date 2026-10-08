import Foundation
import FeedHouseCore
import XCTest

final class TranscriptTests: XCTestCase {
    func testFeedParserReadsTranscriptLinksAndChannelLanguage() throws {
        let result = RSSFeedParser().parse(
            Data(feedWithTranscripts.utf8),
            requestedURL: URL(string: "https://example.com/feed.xml")!
        )
        guard case .success(let podcast) = result, let episode = podcast.episodes.first else {
            return XCTFail("Expected transcripts to not invalidate the podcast")
        }
        XCTAssertEqual(podcast.language, "en-us")
        XCTAssertEqual(episode.transcripts, [
            TranscriptLink(url: URL(string: "https://example.com/one.vtt")!, mimeType: "text/vtt", language: "en", rel: "captions"),
            TranscriptLink(url: URL(string: "https://example.com/one.json")!, mimeType: "application/json"),
            TranscriptLink(url: URL(string: "https://example.com/one.html")!, mimeType: "text/html")
        ])
        XCTAssertEqual(TranscriptLink.preferred(in: episode.transcripts)?.url.pathExtension, "json")
    }

    func testPreferredLinkSkipsUntimedFormats() {
        let links = [
            TranscriptLink(url: URL(string: "https://example.com/t.html")!, mimeType: "text/html"),
            TranscriptLink(url: URL(string: "https://example.com/t.txt")!, mimeType: "text/plain")
        ]
        XCTAssertNil(TranscriptLink.preferred(in: links))
        XCTAssertEqual(TranscriptFormat(mimeType: "application/x-subrip"), .srt)
        XCTAssertEqual(TranscriptFormat(mimeType: "text/vtt; charset=utf-8"), .webVTT)
    }

    func testWebVTTCuesKeepSpeakersAndDropMarkup() throws {
        let vtt = """
        WEBVTT

        NOTE a comment

        intro
        00:00:00.000 --> 00:00:02.500 align:start
        <v Ada Lovelace>Hello &amp; <i>welcome</i>.</v>

        00:02.500 --> 00:04.000
        <v.loud Bob>Second
        line.

        00:05.000 --> 00:04.000
        Backwards timing is ignored.
        """
        let segments = try XCTUnwrap(TranscriptParser.parse(Data(vtt.utf8), format: .webVTT))
        XCTAssertEqual(segments, [
            TranscriptSegment(start: 0, end: 2.5, text: "Hello & welcome.", speaker: "Ada Lovelace"),
            TranscriptSegment(start: 2.5, end: 4, text: "Second line.", speaker: "Bob")
        ])
    }

    func testSRTCues() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,000\r\nOne\r\n\r\n2\r\n01:00:00,500 --> 01:00:01,000\r\nTwo\r\n"
        let segments = try XCTUnwrap(TranscriptParser.parse(Data(srt.utf8), format: .srt))
        XCTAssertEqual(segments.map(\.start), [1, 3_600.5])
        XCTAssertEqual(segments.map(\.text), ["One", "Two"])
    }

    func testJSONSegmentsSkipUntimedAndEmptyEntries() throws {
        let json = """
        {"version":"1.0.0","segments":[
          {"speaker":"Host","startTime":3.5,"endTime":5,"body":"Later"},
          {"startTime":0,"endTime":1,"body":"First"},
          {"body":"No time"},
          {"startTime":2,"body":"  "}
        ]}
        """
        let segments = try XCTUnwrap(TranscriptParser.parse(Data(json.utf8), format: .json))
        XCTAssertEqual(segments, [
            TranscriptSegment(start: 0, end: 1, text: "First"),
            TranscriptSegment(start: 3.5, end: 5, text: "Later", speaker: "Host")
        ])
        XCTAssertNil(TranscriptParser.parse(Data("not json".utf8), format: .json))
    }

    func testParagraphsJoinCuesUntilASentenceEndsAfterThePreferredDuration() {
        let segments = [
            TranscriptSegment(start: 0, end: 8, text: "Every ring is a year"),
            TranscriptSegment(start: 8, end: 16, text: "of weather written in wood."),
            TranscriptSegment(start: 16, end: 22, text: "Wide rings mean rain."),
            TranscriptSegment(start: 22, end: 30, text: "Next thought")
        ]
        let paragraphs = TranscriptParagraphs.group(segments)
        XCTAssertEqual(paragraphs, [
            TranscriptSegment(start: 0, end: 16, text: "Every ring is a year of weather written in wood."),
            TranscriptSegment(start: 16, end: 22, text: "Wide rings mean rain."),
            TranscriptSegment(start: 22, end: 30, text: "Next thought")
        ])
    }

    func testParagraphsNeverRunPastTheMaximumWithoutASentenceEnd() {
        let cue: TimeInterval = 4
        let segments = (0..<10).map { TranscriptSegment(start: Double($0) * cue, end: Double($0) * cue + cue, text: "and") }
        let paragraphs = TranscriptParagraphs.group(segments)
        XCTAssertTrue(paragraphs.allSatisfy { $0.end - $0.start <= TranscriptParagraphs.maximumDuration + cue })
        // The paragraph closes on the first cue boundary at or past the maximum.
        XCTAssertEqual(paragraphs.first?.end, (TranscriptParagraphs.maximumDuration / cue).rounded(.up) * cue)
    }

    func testTimedWordsSplitIntoSentences() {
        let words = [
            ("Inflation ", 0.0), ("rose. ", 0.8), ("Prices ", 1.6), ("climbed ", 2.2), ("3,3%. ", 2.9), ("Weather", 4.0)
        ].map { TranscriptSegment(start: $0.1, end: $0.1 + 0.5, text: $0.0) }
        XCTAssertEqual(TranscriptParagraphs.sentences(from: words), [
            TranscriptSegment(start: 0, end: 1.3, text: "Inflation rose."),
            TranscriptSegment(start: 1.6, end: 3.4, text: "Prices climbed 3,3%."),
            TranscriptSegment(start: 4, end: 4.5, text: "Weather")
        ])
        let rambling = (0..<40).map { TranscriptSegment(start: Double($0), end: Double($0) + 1, text: "um ") }
        XCTAssertTrue(TranscriptParagraphs.sentences(from: rambling).allSatisfy {
            $0.end - $0.start <= TranscriptParagraphs.maximumDuration
        })
    }

    func testParagraphsBreakOnSpeakerChangeAndJoinCJKWithoutSpaces() {
        let segments = [
            TranscriptSegment(start: 0, end: 1, text: "森は", speaker: "A"),
            TranscriptSegment(start: 1, end: 2, text: "覚えている", speaker: "A"),
            TranscriptSegment(start: 2, end: 3, text: "Yes", speaker: "B")
        ]
        XCTAssertEqual(TranscriptParagraphs.group(segments).map(\.text), ["森は覚えている", "Yes"])
    }

    func testGenericDiarizationLabelsAreNotDisplayed() {
        let names = ["SPEAKER_00", "speaker 2", "Speaker-11", "UNKNOWN", "Chris", "Speaker Wes", nil]
        XCTAssertEqual(
            names.map { TranscriptSegment(start: 0, end: 1, text: "x", speaker: $0).displaySpeaker },
            [nil, nil, nil, nil, "Chris", "Speaker Wes", nil]
        )
    }

    func testActiveParagraphIsTheLastStarted() {
        let paragraphs = [0.0, 10, 20].map { TranscriptSegment(start: $0, end: $0 + 10, text: "x") }
        XCTAssertNil(TranscriptParagraphs.activeIndex(in: [], at: 5))
        XCTAssertEqual(TranscriptParagraphs.activeIndex(in: paragraphs, at: 0), 0)
        XCTAssertEqual(TranscriptParagraphs.activeIndex(in: paragraphs, at: 19.9), 1)
        XCTAssertEqual(TranscriptParagraphs.activeIndex(in: paragraphs, at: 500), 2)
    }
}

private let feedWithTranscripts = """
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Show</title><language> EN-US </language><item><title>Episode</title><guid>one</guid><enclosure url="https://example.com/one.mp3"/><podcast:transcript url="https://example.com/one.vtt" type="text/vtt" language="EN" rel="captions"/><podcast:transcript url="https://example.com/one.json" type="application/json"/><podcast:transcript url="https://example.com/one.html" type="text/html"/><podcast:transcript url="" type="text/vtt"/><podcast:transcript url="https://example.com/untyped.vtt"/></item></channel></rss>
"""
