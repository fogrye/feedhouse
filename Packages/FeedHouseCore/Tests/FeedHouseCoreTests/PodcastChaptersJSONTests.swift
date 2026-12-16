import Foundation
import XCTest
@testable import FeedHouseCore

final class PodcastChaptersJSONTests: XCTestCase {
    func testProxyFileMapsToChapters() throws {
        let json = #"{"version":"1.2.0","chapters":[{"startTime":0.0,"title":"Intro"},{"startTime":61.5,"title":"Topic"}]}"#
        XCTAssertEqual(
            PodcastChaptersJSON.parse(Data(json.utf8)),
            [Chapter(title: "Intro", startTime: 0), Chapter(title: "Topic", startTime: 61.5)]
        )
    }

    func testPublisherFileIsSortedAndUnlistedOrInvalidEntriesAreDropped() throws {
        let json = """
        {"version":"1.2.0","title":"Ep","chapters":[
          {"startTime":300,"endTime":400,"title":"Third","img":"https://example.com/3.jpg","url":"https://example.com/3"},
          {"startTime":0,"title":"First","location":{"name":"Paris","geo":"geo:48.85,2.35"}},
          {"startTime":120,"title":"Silence","toc":false},
          {"startTime":200,"title":"Second","toc":true},
          {"startTime":-5,"title":"Negative"},
          {"title":"No start"},
          {"startTime":250,"title":"  "}
        ]}
        """
        XCTAssertEqual(
            PodcastChaptersJSON.parse(Data(json.utf8)),
            [Chapter(title: "First", startTime: 0), Chapter(title: "Second", startTime: 200),
             Chapter(title: "Third", startTime: 300)]
        )
    }

    func testGarbageIsNil() {
        XCTAssertNil(PodcastChaptersJSON.parse(Data("not json".utf8)))
        XCTAssertNil(PodcastChaptersJSON.parse(Data(#"{"segments":[]}"#.utf8)))
    }
}
