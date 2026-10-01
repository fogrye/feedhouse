import Foundation
import PodKnotCore
import XCTest
@testable import PodKnot

/// Transcripts stay in memory only while a screen shows them; the rest stay on disk.
@MainActor
final class TranscriptServiceTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testOnlyShownTranscriptsStayInMemory() throws {
        let store = TranscriptStore(directory: directory.appendingPathComponent("Transcripts"))
        let service = TranscriptService(
            store: store,
            transcriber: OnDeviceTranscriber(modelsDirectory: directory.appendingPathComponent("Models"))
        )
        let episode = Self.episode("e1")
        try store.save(TranscriptDocument(
            source: .onDevice(engine: "Test"), language: "en",
            segments: [TranscriptSegment(start: 0, end: 1, text: "Hello")], createdAt: .now
        ), for: episode.id)

        service.load(episode)
        XCTAssertNil(service.documents[episode.id], "a load without a screen only checks the disk")
        XCTAssertTrue(service.hasSavedTranscript(episode.id))

        service.show(episode)
        service.show(episode)
        XCTAssertNotNil(service.documents[episode.id])
        service.hide(episode.id)
        XCTAssertNotNil(service.documents[episode.id], "another screen still shows it")
        service.hide(episode.id)
        XCTAssertNil(service.documents[episode.id])
    }

    private static func episode(_ guid: String) -> StoredEpisode {
        StoredEpisode(
            id: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: guid),
            title: guid,
            author: nil,
            enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
            publicationDate: nil,
            duration: 60,
            artworkURL: nil,
            progress: 0,
            listening: ListeningState(passID: UUID(), furthestPosition: 0, isPlayed: false, completedAt: nil),
            controlRevision: 0,
            lastListenedAt: nil,
            download: nil,
            chaptersData: nil
        )
    }
}
