import Foundation
import XCTest
@testable import FeedHouseCore

struct MegaphoneFixture: Decodable {
    struct Hop: Decodable {
        let status: Int
        let url: String
    }

    struct Expected: Decodable {
        let spans: [[Int64]]
        let episodeBytes: Int64
        let spanStartBytesHex: [String]

        enum CodingKeys: String, CodingKey {
            case spans
            case episodeBytes = "episode_bytes"
            case spanStartBytesHex = "span_start_bytes_hex"
        }
    }

    let enclosureURL: String
    let chain: [Hop]
    let finalURL: String
    let contentLength: Int64
    let headers: [String: String]
    let expected: Expected

    var payload: String { headers["x-megaphone-payload-2"] ?? "" }

    enum CodingKeys: String, CodingKey {
        case enclosureURL = "enclosure_url"
        case chain
        case finalURL = "final_url"
        case contentLength = "content_length"
        case headers
        case expected
    }

    static let names = ["waveform-1", "waveform-2", "vergecast-1", "vergecast-2"]

    static func load(_ name: String) throws -> MegaphoneFixture {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "megaphone-\(name)", withExtension: "json"))
        return try JSONDecoder().decode(MegaphoneFixture.self, from: Data(contentsOf: url))
    }
}

/// Synthetic session: ID3(0-100) | pre ad(100-400) | ep A(400-1400) | mid ad(1400-1650) | ep B(1650-3650) | post ad(3650-3850)
let megaphoneSyntheticHeader =
    "ad1#399#pre#1#100#c1#false#false,ad2#1649#mid#1#1400#c2#false#false,#3849#post#1#3650##true#true@guid#8000#100"

final class MegaphoneAdMapTests: XCTestCase {
    func testRecordedHeadersProduceTheRecordedSpans() throws {
        for name in MegaphoneFixture.names {
            let fixture = try MegaphoneFixture.load(name)
            let payload = try XCTUnwrap(MegaphonePayload(parsing: fixture.payload), name)
            XCTAssertEqual(payload.bitrate, 160_000, name)
            XCTAssertGreaterThan(payload.id3Size, 0, name)
            let spans = payload.episodeSpans(contentLength: fixture.contentLength)
            XCTAssertEqual(spans.map { [$0.start, $0.end] }, fixture.expected.spans, name)
            // The pre-roll slot starts right after the ID3 tag, so the first span is the tag alone.
            XCTAssertEqual(spans.first, .init(start: 0, end: payload.id3Size), name)
            // Spans and slots tile the file exactly.
            let inserted = payload.slots.filter { $0.end > $0.start }.reduce(Int64(0)) { $0 + $1.end - $1.start }
            XCTAssertEqual(spans.reduce(Int64(0)) { $0 + ($1.end - $1.start) } + inserted, fixture.contentLength, name)
            XCTAssertTrue(fixture.expected.spanStartBytesHex[0].hasPrefix("494433"), name)
            XCTAssertTrue(fixture.expected.spanStartBytesHex.dropFirst().allSatisfy { $0.hasPrefix("fffb") }, name)
        }
    }

    func testRecordedMapsMatchTheRecordedSizesAndDurations() throws {
        for name in MegaphoneFixture.names {
            let fixture = try MegaphoneFixture.load(name)
            let map = try XCTUnwrap(MegaphoneAdMap(payload: fixture.payload, contentLength: fixture.contentLength), name)
            XCTAssertEqual(map.adFreeSize, fixture.expected.episodeBytes, name)
            let id3 = map.spans[0].end
            XCTAssertEqual(map.adFreeDuration, Double(fixture.expected.episodeBytes - id3) * 8 / 160_000, accuracy: 1e-6, name)
            XCTAssertEqual(map.sessionDuration, Double(fixture.contentLength - id3) * 8 / 160_000, accuracy: 1e-6, name)
            // Inserted ranges are the gaps between the recorded spans.
            let trailing = fixture.expected.spans.last?[1] ?? 0 < fixture.contentLength ? 1 : 0
            XCTAssertEqual(map.insertedRanges.count, fixture.expected.spans.count - 1 + trailing, name)
            let insertedSeconds = map.insertedRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
            XCTAssertEqual(insertedSeconds, map.sessionDuration - map.adFreeDuration, accuracy: 1e-6, name)
        }
    }

    func testTheVergecastSessionsHaveTheirRecordedAdFreeDuration() throws {
        let fixture = try MegaphoneFixture.load("vergecast-1")
        let map = try XCTUnwrap(MegaphoneAdMap(payload: fixture.payload, contentLength: fixture.contentLength))
        XCTAssertEqual(map.adFreeSize, 43_396_254)
        XCTAssertEqual(map.adFreeDuration, 2166.75, accuracy: 0.01)
    }

    func testTwoSessionsOfOneEpisodeShareTheAdFreeTimeline() throws {
        // Same episode audio (ID3 + 3000 bytes), different ads around and inside it.
        let first = try XCTUnwrap(MegaphoneAdMap(payload: megaphoneSyntheticHeader, contentLength: 3850))
        let secondHeader = "a#399#pre#1#100###,b#3199#mid#1#3000###@guid#8000#100"
        // ID3 [0,100) + episode [400,3000) + [3200,3600) = 3100 bytes, like the first session.
        let second = try XCTUnwrap(MegaphoneAdMap(payload: secondHeader, contentLength: 3600))
        XCTAssertEqual(first.adFreeSize, second.adFreeSize)
        XCTAssertEqual(first.adFreeDuration, second.adFreeDuration, accuracy: 1e-9)
        XCTAssertNotEqual(first.sessionDuration, second.sessionDuration)
    }

    func testParserKeepsEmptyAndMalformedSlotsHarmless() throws {
        let payload = try XCTUnwrap(MegaphonePayload(
            parsing: "a#99#pre#1#50###,#200#pre#2#100##true#true,#200#pre#3#201###@g#128000#10"))
        XCTAssertEqual(payload.bitrate, 128_000)
        XCTAssertEqual(payload.id3Size, 10)
        // The header's end is inclusive; an empty slot (start = end + 1) becomes start == end.
        XCTAssertEqual(payload.slots.map { [$0.start, $0.end] }, [[50, 100], [100, 201], [201, 201]])
        XCTAssertEqual(payload.episodeSpans(contentLength: 1000).map { [$0.start, $0.end] }, [[0, 50], [201, 1000]])
    }

    func testEpisodeSpansClampMergeAndDropEmptySlots() throws {
        let payload = try XCTUnwrap(MegaphonePayload(
            parsing: "a#99#pre#1#50###,#200#pre#2#100###,#150#pre#3#120###,#999#post#1#900###@g#1000#10"))
        XCTAssertEqual(payload.episodeSpans(contentLength: 1000).map { [$0.start, $0.end] }, [[0, 50], [201, 900]])
        let plain = try XCTUnwrap(MegaphonePayload(parsing: "@g#1000#0"))
        XCTAssertEqual(plain.episodeSpans(contentLength: 500), [.init(start: 0, end: 500)])
    }

    func testGarbageIsRejected() {
        for value in ["", "no-trailer", "#x#pre#1#5###@g#1#1", "#9#pre#1#5###@g#0#1", "#9#pre#1@g#1#1"] {
            XCTAssertNil(MegaphonePayload(parsing: value), value)
            XCTAssertNil(MegaphoneAdMap(payload: value, contentLength: 1000), value)
        }
    }

    func testAMapNeedsABitrateAndEpisodeAudio() {
        XCTAssertNil(MegaphoneAdMap(payload: "@g##100", contentLength: 1000))
        // Slots cover everything except the ID3 tag.
        XCTAssertNil(MegaphoneAdMap(payload: "a#3849#pre#1#100###@g#8000#100", contentLength: 3850))
    }

    func testSyntheticSessionMapsTimesBothWays() throws {
        let map = try XCTUnwrap(MegaphoneAdMap(payload: megaphoneSyntheticHeader, contentLength: 3850))
        XCTAssertEqual(map.spans.map { [$0.start, $0.end] }, [[0, 100], [400, 1400], [1650, 3650]])
        XCTAssertEqual(map.adFreeSize, 3100)
        // Bitrate 8000 bps is 1000 B/s after the 100 byte ID3 tag.
        XCTAssertEqual(map.adFreeDuration, 3.0, accuracy: 1e-9)
        XCTAssertEqual(map.sessionDuration, 3.75, accuracy: 1e-9)
        XCTAssertEqual(map.sessionTime(adFree: 0), 0.3, accuracy: 1e-9)
        XCTAssertEqual(map.sessionTime(adFree: 1.0), 1.55, accuracy: 1e-9)
        XCTAssertEqual(map.adFreeTime(session: 1.55), 1.0, accuracy: 1e-9)
        XCTAssertEqual(map.adFreeTime(session: 0.1), 0.0, accuracy: 1e-9)
        // Inside the mid-roll (1.3 - 1.55 s) a time snaps to the ad's end.
        XCTAssertEqual(map.adFreeTime(session: 1.4), 1.0, accuracy: 1e-9)
        for adFree in [0.0, 0.05, 0.5, 1.0, 2.0, 2.9] {
            XCTAssertEqual(map.adFreeTime(session: map.sessionTime(adFree: adFree)), adFree, accuracy: 1e-9)
        }
    }

    func testSyntheticInsertedRangesAreTheAdsInSessionSeconds() throws {
        let map = try XCTUnwrap(MegaphoneAdMap(payload: megaphoneSyntheticHeader, contentLength: 3850))
        let ranges = map.insertedRanges
        XCTAssertEqual(ranges.count, 3)
        XCTAssertEqual(ranges[0].lowerBound, 0.0, accuracy: 1e-9)
        XCTAssertEqual(ranges[0].upperBound, 0.3, accuracy: 1e-9)
        XCTAssertEqual(ranges[1].lowerBound, 1.3, accuracy: 1e-9)
        XCTAssertEqual(ranges[1].upperBound, 1.55, accuracy: 1e-9)
        XCTAssertEqual(ranges[2].lowerBound, 3.55, accuracy: 1e-9)
        XCTAssertEqual(ranges[2].upperBound, 3.75, accuracy: 1e-9)
    }

    func testTheID3TagCountsInTheAdFreeTimelineOnlyWhenTheFirstSpanStartsAtZero() throws {
        // No leading tag span: the file starts with a 200 byte ad, then 1000 bytes of episode.
        let map = try XCTUnwrap(MegaphoneAdMap(payload: "a#199#pre#1#0###@g#8000#100", contentLength: 1200))
        XCTAssertEqual(map.adFreeSize, 1000)
        XCTAssertEqual(map.adFreeDuration, 1.0, accuracy: 1e-9)
        XCTAssertEqual(map.sessionTime(adFree: 0), 0.1, accuracy: 1e-9)
        XCTAssertEqual(map.adFreeTime(session: 0.6), 0.5, accuracy: 1e-9)
    }

    func testMapsSurviveEncoding() throws {
        let session = MegaphoneSession(
            sessionURL: URL(string: "https://dcs.megaphone.fm/ep.mp3")!,
            map: try XCTUnwrap(MegaphoneAdMap(payload: megaphoneSyntheticHeader, contentLength: 3850)))
        let decoded = try JSONDecoder().decode(MegaphoneSession.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(decoded, session)
    }
}
