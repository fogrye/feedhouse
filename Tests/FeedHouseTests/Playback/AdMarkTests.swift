import FeedHouseCore
import XCTest
@testable import FeedHouse

final class AdMarkTests: XCTestCase {
    private func segment(_ start: TimeInterval, _ end: TimeInterval, _ kind: ListeningSegmentKind) -> ListeningSegment {
        ListeningSegment(start: start, end: end, kind: kind, confidence: 1)
    }

    func testMarksKeepOnlyPromotionsInTimeOrder() {
        let marks = AdMark.make(
            [
                segment(900, 930, .selfPromotion),
                segment(0, 20, .intro),
                segment(400, 445, .hostReadAd),
                segment(1950, 1979, .outro)
            ],
            action: .speedUp
        )

        XCTAssertEqual(marks.map(\.range), [400 ..< 445, 900 ..< 930])
        XCTAssertEqual(marks.map(\.kind), [.hostReadAd, .selfPromotion])
        XCTAssertEqual(Set(marks.map(\.action)), [.speedUp])
    }

    func testMarksUseThePodcastsOwnPromotionsAction() {
        let settings = SectionPlaybackSettings(promotions: .speedUp)
        let override = PodcastSectionOverride(promotions: .skip)
        let effective = PodcastSectionOverride.effective(settings: settings, override: override)

        let marks = AdMark.make([segment(10, 40, .hostReadAd)], action: effective.promotions)

        XCTAssertEqual(marks.map(\.action), [.skip])
    }

    func testChapterOverlapSumsMarksInsideTheChapterOnly() {
        let marks = AdMark.make(
            [segment(300, 345, .hostReadAd), segment(600, 700, .hostReadAd), segment(1900, 1930, .selfPromotion)],
            action: .play
        )

        XCTAssertEqual(ChapterAdLabel.overlap(of: 330 ..< 650, marks: marks), 15 + 50)
        XCTAssertEqual(ChapterAdLabel.overlap(of: 650 ..< 980, marks: marks), 50)
        XCTAssertEqual(ChapterAdLabel.overlap(of: 980 ..< 1640, marks: marks), 0)
    }

    func testOverlappingMarksCountOnce() {
        let marks = AdMark.make([segment(0, 60, .hostReadAd), segment(30, 90, .selfPromotion)], action: .play)

        XCTAssertEqual(ChapterAdLabel.overlap(of: 0 ..< 120, marks: marks), 90)
    }

    func testSummaryTextNamesTheAction() {
        let chapters = [Chapter(title: "A", startTime: 0), Chapter(title: "B", startTime: 330)]
        func text(_ action: SectionAction) -> String? {
            let marks = AdMark.make([segment(400, 445, .hostReadAd)], action: action)
            return ChapterAdLabel.summary(chapters: chapters, index: 1, duration: 1_000, marks: marks)?.text
        }

        XCTAssertEqual(text(.play), "Ad 0:45")
        XCTAssertEqual(text(.speedUp), "Ad 0:45 · faster")
        XCTAssertEqual(text(.skip), "Ad 0:45 · skipped")
        let marks = AdMark.make([segment(400, 445, .hostReadAd)], action: .play)
        XCTAssertNil(ChapterAdLabel.summary(chapters: chapters, index: 0, duration: 1_000, marks: marks))
    }
}
