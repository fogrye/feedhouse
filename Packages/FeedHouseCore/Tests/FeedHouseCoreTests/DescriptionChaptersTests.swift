import FeedHouseCore
import XCTest

final class DescriptionChaptersTests: XCTestCase {
    func testLiftsParenthesizedListAndItsHeading() {
        let result = DescriptionChapters.extract(from: """
        <p>We talk about habits.</p><p><strong>Chapters:</strong></p>\
        <p>(00:00) Intro</p><p>(02:35) Limiting beliefs</p><p>(1:02:03) Wrap-up</p>\
        <p>Follow us on socials.</p>
        """)

        XCTAssertEqual(result.chapters, [
            Chapter(title: "Intro", startTime: 0),
            Chapter(title: "Limiting beliefs", startTime: 155),
            Chapter(title: "Wrap-up", startTime: 3_723)
        ])
        XCTAssertEqual(result.notes, "<p>We talk about habits.</p><p>Follow us on socials.</p>")
    }

    func testLiftsListGluedToTheEndOfAParagraph() {
        let result = DescriptionChapters.extract(from: """
        <p>Book a call: https://example.com/Timestamps: 00:00 He built it01:11 Your team \
        02:16 &mdash; The decision</p><p>Thanks for listening.</p>
        """)

        XCTAssertEqual(result.chapters.map(\.startTime), [0, 71, 136])
        XCTAssertEqual(result.chapters.first?.title, "He built it")
        XCTAssertEqual(result.notes, "<p>Book a call: https://example.com/</p><p>Thanks for listening.</p>")
    }

    func testLiftsTitleFirstBulletsAndDropsTheEmptyList() {
        let result = DescriptionChapters.extract(from: """
        <p>A deep dive.</p><p>We discuss:</p><ul>\
        <li>Our guest's path to medicine [3:30];</li>\
        <li>Reframing prevention [9:30];</li>\
        <li>Closing reflections [1:55:15]; and</li>\
        <li>More.</li></ul>
        """)

        XCTAssertEqual(result.chapters, [
            Chapter(title: "Our guest's path to medicine", startTime: 210),
            Chapter(title: "Reframing prevention", startTime: 570),
            Chapter(title: "Closing reflections", startTime: 6_915)
        ])
        XCTAssertEqual(result.notes, "<p>A deep dive.</p><ul><li>More.</li></ul>")
    }

    func testReadsRangesAndSkipsOutOfOrderTypos() {
        let result = DescriptionChapters.extract(from: """
        00:00 – 00:34 – Intro
        00:34 – 06:00 – Background
        06:00 – 11:00 – Risks
        11:00 Mindset
        01:00 Typo
        11:00 Duplicate
        20:00 Outro
        25:00 Bonus
        """)

        XCTAssertEqual(result.chapters.map(\.title), ["Intro", "Background", "Risks", "Mindset", "Outro", "Bonus"])
        XCTAssertNil(result.notes)
    }

    func testBridgesNestedLinksAndKeepsThem() {
        let result = DescriptionChapters.extract(from: """
        <ul><li><a href="#t=00:00">00:00</a> Welcome</li>\
        <li><a href="#t=01:17">01:17</a> Foldables<ul><li><a href="https://example.com">Flag docs</a></li></ul></li>\
        <li><a href="#t=07:03">07:03</a> Agents</li></ul>
        """)

        XCTAssertEqual(result.chapters.map(\.startTime), [0, 77, 423])
        XCTAssertEqual(result.notes, #"<ul><li><ul><li><a href="https://example.com">Flag docs</a></li></ul></li></ul>"#)
    }

    func testDropsChaptersPastTheEndButStillHidesThem() {
        let result = DescriptionChapters.extract(
            from: "<p>0:00 Intro<br>3:52 Story<br>8:01 Beach<br>52:08 Outro</p>",
            duration: 3_000
        )

        XCTAssertEqual(result.chapters.map(\.title), ["Intro", "Story", "Beach"])
        XCTAssertNil(result.notes)
    }

    func testLeavesNotesWithoutChapterListsUntouched() {
        let notes = [
            "<p>Doors at 7:00 PM, show at 8:30 PM, afterparty 11:15 pm.</p>",
            "<p>At 12:21 am she called. By 1:05 the police arrived, and at 3:40 it was over.</p>",
            "<p>Hear interviews with Quinn Hughes (43:00), Brady Tkachuk (1:00:00), and Sidney Crosby (1:17:00).</p>",
            "<p>We made it in one piece... 16:07, 31:31</p>",
            "<p>Content warning at approx. timestamp 29:00 to 30:30.</p>",
            "<p>Readings:</p><p>Matthew 5:13</p><p>Matthew 5:14</p><p>Matthew 5:16</p>"
        ]

        for note in notes {
            let result = DescriptionChapters.extract(from: note)
            XCTAssertEqual(result.chapters, [], note)
            XCTAssertEqual(result.notes, note, note)
        }
    }

    func testAcceptsTwoEntriesOnlyUnderAChapterHeading() {
        let headed = DescriptionChapters.extract(from: "<p>Timestamps</p><p>6:00 Interview</p><p>14:00 Wrap</p>")
        let bare = DescriptionChapters.extract(from: "<p>6:00 Interview</p><p>14:00 Wrap</p>")

        XCTAssertEqual(headed.chapters.count, 2)
        XCTAssertNil(headed.notes)
        XCTAssertEqual(bare.chapters, [])
    }

    func testKeepsProseThatOnlyMentionsAHeadingWord() {
        let result = DescriptionChapters.extract(
            from: "<p>She highlights why sleep matters</p><p>0:00 Intro</p><p>1:00 Sleep</p><p>2:00 Wrap</p>"
        )

        XCTAssertEqual(result.chapters.count, 3)
        XCTAssertEqual(result.notes, "<p>She highlights why sleep matters</p>")
    }

    func testReadsSpaceSeparatedTitleFirstListsUnderAChapterHeading() {
        let result = DescriptionChapters.extract(from: """
        <p>Notes.</p><p><strong>⏱️ Chapters:</strong></p>\
        <p><strong>What Do I Do?  00:00</strong></p><p><strong>The Action  05:09</strong></p>\
        <p><strong>Making Your Move    26:31</strong></p>
        """)

        XCTAssertEqual(result.chapters.map(\.startTime), [0, 309, 1_591])
        XCTAssertEqual(result.notes, "<p>Notes.</p>")
    }
}
