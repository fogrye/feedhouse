import Foundation
import FeedHouseCore
import XCTest
@testable import FeedHouse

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

    /// Counts chapter-making calls and returns fixed chapters.
    private actor ChapterMakerStub {
        private(set) var calls = 0
        let chapters = [Chapter(title: "Opening", startTime: 0), Chapter(title: "Interview", startTime: 900)]

        var origin = ChapterOrigin.onDevice

        func make() -> GeneratedChapters {
            calls += 1
            return GeneratedChapters(chapters: chapters, origin: origin)
        }

        func setOrigin(_ origin: ChapterOrigin) {
            self.origin = origin
        }
    }

    private func followedEpisodes(chapters: [Chapter] = []) async throws -> (LibraryStore, EpisodeID) {
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let outcome = try await library.follow(Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Example",
            episodes: [Episode(guid: "e1", title: "One", enclosureURL: URL(string: "https://example.com/e1.mp3")!,
                               duration: 1_800, chapters: chapters)]
        ))
        let feedID = try XCTUnwrap(outcome.newFeedID)
        return (library, EpisodeID(feedID: feedID, guid: "e1"))
    }

    private func service(
        library: LibraryStore, stub: ChapterMakerStub, cloud: CloudModelClient? = nil
    ) throws -> (TranscriptService, TranscriptStore) {
        let store = TranscriptStore(directory: directory.appendingPathComponent("Transcripts"))
        let service = TranscriptService(
            store: store,
            transcriber: OnDeviceTranscriber(modelsDirectory: directory.appendingPathComponent("Models")),
            library: library,
            cloud: cloud,
            makeChapters: { _, _ in await stub.make() }
        )
        return (service, store)
    }

    private static let document = TranscriptDocument(
        source: .onDevice(engine: "Test"), language: "en",
        segments: [TranscriptSegment(start: 0, end: 1, text: "Hello")], createdAt: .now
    )

    func testShowingASavedTranscriptMakesChaptersOnce() async throws {
        let (library, id) = try await followedEpisodes()
        let stub = ChapterMakerStub()
        let (service, store) = try service(library: library, stub: stub)
        try store.save(Self.document, for: id)
        let episode = try XCTUnwrap(library.episode(id: id))

        service.show(episode)
        await service.finish(id)
        let made = stub.chapters
        XCTAssertEqual(library.episode(id: id)?.chapters, made)
        XCTAssertEqual(library.episode(id: id)?.chaptersWereGenerated, true)

        service.hide(id)
        service.show(try XCTUnwrap(library.episode(id: id)))
        await service.finish(id)
        let calls = await stub.calls
        XCTAssertEqual(calls, 1, "chapters already made are kept")
    }

    func testFeedChaptersAreNeverReplaced() async throws {
        let declared = [Chapter(title: "Intro", startTime: 0), Chapter(title: "News", startTime: 90)]
        let (library, id) = try await followedEpisodes(chapters: declared)
        let stub = ChapterMakerStub()
        let (service, store) = try service(library: library, stub: stub)
        try store.save(Self.document, for: id)

        service.makeChapters(for: id, again: true)
        await service.finish(id)
        let calls = await stub.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(library.episode(id: id)?.chapters, declared)
    }

    func testNoTranscriptMakesNoChapters() async throws {
        let (library, id) = try await followedEpisodes()
        let stub = ChapterMakerStub()
        let (service, _) = try service(library: library, stub: stub)

        service.makeChapters(for: id)
        await service.finish(id)
        let calls = await stub.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(library.episode(id: id)?.chaptersWereGenerated, false)
    }

    /// Chapters the device could only name by their opening words are made again once a cloud model is connected,
    /// and kept after that.
    func testAConnectedCloudModelRemakesChaptersTheDeviceOnlyNamed() async throws {
        let (library, id) = try await followedEpisodes()
        let stub = ChapterMakerStub()
        await stub.setOrigin(.openingWords)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let cloud = CloudModelClient(secrets: InMemorySecrets(), defaultsSuite: suite)
        let (service, store) = try service(library: library, stub: stub, cloud: cloud)
        try store.save(Self.document, for: id)

        service.makeChapters(for: id)
        await service.finish(id)
        service.makeChapters(for: id)
        await service.finish(id)
        var calls = await stub.calls
        XCTAssertEqual(calls, 1, "without a cloud model, opening words are kept")

        defaults.set(CloudModelKind.apiKey.rawValue, forKey: CloudModelPreferences.kindKey)
        defaults.set("https://example.com/v1", forKey: CloudModelPreferences.baseURLKey)
        defaults.set("test-model", forKey: CloudModelPreferences.modelKey)
        await stub.setOrigin(.cloud(model: "test-model"))
        service.makeChapters(for: id)
        await service.finish(id)
        XCTAssertEqual(library.episode(id: id)?.generatedChaptersOrigin, .cloud(model: "test-model"))
        service.makeChapters(for: id)
        await service.finish(id)
        calls = await stub.calls
        XCTAssertEqual(calls, 2, "chapters from the cloud model are kept")
    }

    func testModelRepliesBecomeTitlesOrAreDropped() {
        XCTAssertEqual(TranscriptChapterMaker.cleanedTitle("Title: \"the battle for your soul.\"\nIt covers…"),
                       "The battle for your soul")
        XCTAssertNil(TranscriptChapterMaker.cleanedTitle("I'm sorry, but I can't help with that."))
        XCTAssertNil(TranscriptChapterMaker.cleanedTitle("This chapter is about many different things that the hosts discuss"))
    }

    func testOpeningWordsNameAChapterWithoutAModel() {
        XCTAssertEqual(TranscriptChapterMaker.openingWords(of: "Мої вітання, пане Євгене. Привіт."), "Мої вітання, пане Євгене")
        XCTAssertEqual(
            TranscriptChapterMaker.openingWords(of: "в цих умовах, але просто. Бізнес не може повністю зупинитись, бо треба працювати."),
            "Бізнес не може повністю зупинитись, бо треба працювати"
        )
        XCTAssertEqual(TranscriptChapterMaker.openingWords(of: "Today we talk about the long history of podcast apps."),
                       "Today we talk about the long history of…")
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
