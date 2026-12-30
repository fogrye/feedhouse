import Foundation
import XCTest
@testable import FeedHouseCore

final class ListeningSegmentTests: XCTestCase {
    private func segment(_ start: Double, _ end: Double, _ kind: ListeningSegmentKind) -> ListeningSegment {
        ListeningSegment(start: start, end: end, kind: kind, confidence: 0.9)
    }

    func testParserReadsValidSegments() throws {
        let json = """
        {"version":"1.0","segments":[
        {"start":12.3,"end":45.6,"kind":"hostReadAd","confidence":0.9,"source":"x"},
        {"start":0,"end":10,"kind":"intro","confidence":0.5}]}
        """
        let parsed = try XCTUnwrap(ListeningSegmentsParser.parse(Data(json.utf8)))
        XCTAssertEqual(parsed, [
            ListeningSegment(start: 0, end: 10, kind: .intro, confidence: 0.5),
            ListeningSegment(start: 12.3, end: 45.6, kind: .hostReadAd, confidence: 0.9)
        ])
    }

    func testParserDropsUnknownKindsAndBadRanges() throws {
        let json = """
        {"segments":[
        {"start":1,"end":5,"kind":"sponsorBlock","confidence":1},
        {"start":8,"end":8,"kind":"outro","confidence":1},
        {"start":9,"end":3,"kind":"outro","confidence":1},
        {"start":-2,"end":3,"kind":"outro","confidence":1},
        {"start":20,"end":30,"kind":"selfPromotion","confidence":1}]}
        """
        let parsed = try XCTUnwrap(ListeningSegmentsParser.parse(Data(json.utf8)))
        XCTAssertEqual(parsed, [ListeningSegment(start: 20, end: 30, kind: .selfPromotion, confidence: 1)])
    }

    func testParserSortsByStart() throws {
        let json = """
        {"segments":[{"start":50,"end":60,"kind":"outro","confidence":1},
        {"start":5,"end":6,"kind":"intro","confidence":1}]}
        """
        let parsed = try XCTUnwrap(ListeningSegmentsParser.parse(Data(json.utf8)))
        XCTAssertEqual(parsed.map(\.start), [5, 50])
    }

    func testParserReturnsNilForGarbage() {
        XCTAssertNil(ListeningSegmentsParser.parse(Data("not json".utf8)))
        XCTAssertNil(ListeningSegmentsParser.parse(Data("{\"version\":\"1.0\"}".utf8)))
        XCTAssertEqual(ListeningSegmentsParser.parse(Data("{\"segments\":[]}".utf8)), [])
    }

    func testPromotionsKeepOnlyHostReadAdsAndSelfPromotions() {
        let segments = [
            segment(0, 10, .intro), segment(20, 30, .hostReadAd), segment(40, 50, .selfPromotion),
            segment(60, 70, .outro)
        ]
        XCTAssertEqual(
            PlaybackSections.promotions(segments, settings: SectionPlaybackSettings(promotions: .skip)),
            [PlaybackSection(range: 20..<30, action: .skip), PlaybackSection(range: 40..<50, action: .skip)]
        )
    }

    func testPlayActionDropsEverything() {
        let segments = [segment(20, 30, .hostReadAd)]
        XCTAssertEqual(PlaybackSections.promotions(segments, settings: SectionPlaybackSettings(promotions: .play)), [])
    }

    func testOverlappingAndTouchingPromotionsMerge() {
        let segments = [
            segment(50, 60, .selfPromotion), segment(10, 30, .hostReadAd), segment(20, 40, .selfPromotion),
            segment(40, 45, .hostReadAd)
        ]
        XCTAssertEqual(
            PlaybackSections.promotions(segments, settings: SectionPlaybackSettings(promotions: .speedUp)),
            [PlaybackSection(range: 10..<45, action: .speedUp), PlaybackSection(range: 50..<60, action: .speedUp)]
        )
    }

    func testTimeSavedCountsOnlySectionsStillAhead() {
        func saved(_ action: SectionAction, from position: TimeInterval = 0, rate: Double = 1) -> TimeInterval {
            PlaybackSections.timeSaved(
                by: [PlaybackSection(range: 0..<30, action: action), PlaybackSection(range: 100..<160, action: action)],
                from: position, duration: 140, rate: rate, speedUpRate: 2
            )
        }
        XCTAssertEqual(saved(.skip), 70, "the second section is cut at the episode's end")
        XCTAssertEqual(saved(.speedUp), 35)
        XCTAssertEqual(saved(.play), 0)
        XCTAssertEqual(saved(.skip, from: 10), 40, "the section playback is inside plays in full")
        XCTAssertEqual(saved(.skip, from: 120), 0)
        XCTAssertEqual(saved(.speedUp, rate: 1.6), 14, accuracy: 0.001)
        XCTAssertEqual(saved(.speedUp, rate: 2.5), 0, "already faster than the speed-up")
    }

    func testSettingsDefaults() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ListeningSegmentTests.defaults"))
        defaults.removePersistentDomain(forName: "ListeningSegmentTests.defaults")
        let settings = SectionPlaybackSettings(defaults: defaults)
        XCTAssertEqual(settings, SectionPlaybackSettings(insertedAds: .skip, promotions: .speedUp, speedUpRate: 2))
    }

    func testSettingsReadStoredValuesAndIgnoreGarbage() throws {
        let name = "ListeningSegmentTests.stored"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defaults.set("play", forKey: SectionPlaybackSettings.insertedAdsKey)
        defaults.set("bogus", forKey: SectionPlaybackSettings.promotionsKey)
        defaults.set(3.0, forKey: SectionPlaybackSettings.speedUpRateKey)
        let settings = SectionPlaybackSettings(defaults: defaults)
        XCTAssertEqual(settings.insertedAds, .play)
        XCTAssertEqual(settings.promotions, .speedUp)
        XCTAssertEqual(settings.speedUpRate, 3)
        defaults.removePersistentDomain(forName: name)
    }
}
