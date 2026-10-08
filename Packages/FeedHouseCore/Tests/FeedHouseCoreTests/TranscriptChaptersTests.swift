import Foundation
import FeedHouseCore
import XCTest

final class TranscriptChaptersTests: XCTestCase {
    /// One block a minute; each block's vector names its topic, with a little noise.
    private func episode(topics: [Int]) -> (vectors: [[Double]], starts: [TimeInterval], duration: TimeInterval) {
        let vectors = topics.enumerated().map { block, topic in
            (0..<4).map { $0 == topic ? 1 : Double((block * 7 + $0 * 13) % 11) / 200 }
        }
        return (vectors, topics.indices.map { Double($0) * 60 }, Double(topics.count) * 60)
    }

    func testChaptersStartWhereTheSubjectChanges() {
        let (vectors, starts, duration) = episode(topics: Array(repeating: 0, count: 10)
            + Array(repeating: 1, count: 10) + Array(repeating: 2, count: 10))
        XCTAssertEqual(TranscriptChapters.boundaries(vectors: vectors, starts: starts, duration: duration), [10, 20])
    }

    /// The number of chapters follows the content: an hour with one change of subject gets one cut, not one
    /// every few minutes.
    func testALongEpisodeWithOneChangeGetsOneCut() {
        let (vectors, starts, duration) = episode(topics: Array(repeating: 0, count: 30) + Array(repeating: 1, count: 30))
        XCTAssertEqual(TranscriptChapters.boundaries(vectors: vectors, starts: starts, duration: duration), [30])
    }

    func testOneSubjectThroughoutGivesNoChapters() {
        let (vectors, starts, duration) = episode(topics: Array(repeating: 0, count: 40))
        XCTAssertEqual(TranscriptChapters.boundaries(vectors: vectors, starts: starts, duration: duration), [])
    }

    func testShortEpisodesGetNoChapters() {
        let (vectors, starts, duration) = episode(topics: Array(repeating: 0, count: 2) + Array(repeating: 1, count: 3))
        XCTAssertEqual(TranscriptChapters.boundaries(vectors: vectors, starts: starts, duration: duration), [])
    }

    func testNoChapterIsShorterThanTheMinimum() {
        // Changes at 2 and 28 minutes would leave a two-minute first and last chapter.
        let (vectors, starts, duration) = episode(topics: Array(repeating: 0, count: 2)
            + Array(repeating: 1, count: 26) + Array(repeating: 2, count: 2))
        let boundaries = TranscriptChapters.boundaries(vectors: vectors, starts: starts, duration: duration)
        XCTAssertFalse(boundaries.contains(2))
        XCTAssertFalse(boundaries.contains(28))
        let edges = [0] + boundaries.map { starts[$0] } + [duration]
        XCTAssertTrue(zip(edges, edges.dropFirst()).allSatisfy { $1 - $0 >= TranscriptChapters.minimumChapterDuration })
    }

    func testBlocksJoinParagraphsIntoMinutes() {
        let segments = (0..<30).map { index in
            TranscriptSegment(start: Double(index) * 10, end: Double(index) * 10 + 9, text: "Sentence \(index).")
        }
        let blocks = TranscriptChapters.blocks(from: segments)
        XCTAssertEqual(blocks.map(\.start), [0, 60, 120, 180, 240])
        XCTAssertTrue(blocks[0].text.hasPrefix("Sentence 0. Sentence 1."))
        XCTAssertEqual(blocks.last?.end, 299)
    }

    func testCloudPromptTimesEachBlock() {
        let blocks = [TranscriptSegment(start: 0, end: 59, text: "Hello."),
                      TranscriptSegment(start: 4_530, end: 4_589, text: "Bye.")]
        XCTAssertEqual(TranscriptChapters.cloudPrompt(blocks: blocks), "[00:00] Hello.\n[75:30] Bye.")
    }

    func testCloudChaptersFollowTheDeviceRules() throws {
        let reply = """
            Here you go:
            ```json
            {"chapters":[{"start":1500,"title":" Interview "},{"start":30,"title":"Intro"},
            {"start":1560,"title":"Too close"},{"start":1700,"title":""},{"start":3500,"title":"Too late"}]}
            ```
            """
        let chapters = try XCTUnwrap(TranscriptChapters.parseCloudChapters(reply, duration: 3_600))
        XCTAssertEqual(chapters, [Chapter(title: "Intro", startTime: 0), Chapter(title: "Interview", startTime: 1_500)])
    }

    func testOneCloudChapterIsNone() {
        XCTAssertEqual(TranscriptChapters.parseCloudChapters(#"{"chapters":[{"start":0,"title":"All"}]}"#,
                                                             duration: 3_600), [])
    }

    func testCloudReplyThatIsNotChaptersIsUnusable() {
        XCTAssertNil(TranscriptChapters.parseCloudChapters("Sorry, I can't help with that.", duration: 3_600))
        XCTAssertNil(TranscriptChapters.parseCloudChapters(#"{"titles":["A"]}"#, duration: 3_600))
    }
}
