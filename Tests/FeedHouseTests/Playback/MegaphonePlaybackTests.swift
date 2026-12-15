import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore
// swiftlint:disable line_length

/// The synthetic session from the proxy's tests: ads at bytes 100…399 (pre-roll), 1400…1649 and 3650…3849 of a
/// 3850-byte file at 8000 bps (one byte a millisecond), so the ad-free audio is 3000 ms after the 100-byte tag.
private let syntheticPayload =
    "ad1#399#pre#1#100#c1#false#false,ad2#1649#mid#1#1400#c2#false#false,#3849#post#1#3650##true#true@guid#8000#100"

private func syntheticMap() throws -> MegaphoneAdMap {
    try XCTUnwrap(MegaphoneAdMap(payload: syntheticPayload, contentLength: 3850))
}

private let megaphoneEnclosure = URL(string: "https://chrt.fm/track/abc/traffic.megaphone.fm/EP1.mp3")!

private func sessionURL(_ number: Int) -> URL {
    URL(string: "https://traffic.megaphone.fm/session\(number).mp3")!
}

/// Stands in for the resolver: answers with the given results in order (the last one repeats) and records the URLs
/// it was asked about.
private final class ResolverProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let results: [MegaphoneSession?]
    private var asked: [URL] = []

    init(_ results: [MegaphoneSession?]) {
        self.results = results
    }

    var calls: [URL] { lock.withLock { asked } }

    var resolution: MegaphoneResolution {
        { [self] url in
            lock.withLock { () -> MegaphoneSession? in
                asked.append(url)
                return results.isEmpty ? nil : results[min(asked.count, results.count) - 1]
            }
        }
    }
}

extension XCTestCase {
    @MainActor
    fileprivate func eventually(
        _ description: String, timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(description)")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

final class PlaybackTimelineTests: XCTestCase {
    func testWithoutAMapBothTimelinesAreTheSame() {
        let timeline = PlaybackTimeline(map: nil)
        XCTAssertFalse(timeline.isMapped)
        XCTAssertEqual(timeline.adFree(session: 12.5), 12.5)
        XCTAssertEqual(timeline.session(adFree: 12.5), 12.5)
        XCTAssertTrue(timeline.entries(for: PlaybackSectionPlan()).isEmpty)
        XCTAssertNil(timeline.adEnd(at: 12.5, tolerance: 1))
    }

    func testAdFreeSecondsMapToSessionSecondsAroundTheInsertedAds() throws {
        let timeline = PlaybackTimeline(map: try syntheticMap())
        // Time 0 starts after the pre-roll; the mid-roll sits 0.7 s into the episode.
        XCTAssertEqual(timeline.session(adFree: 0), 0.3, accuracy: 1e-9)
        XCTAssertEqual(timeline.session(adFree: 0.7), 1.0, accuracy: 1e-9)
        XCTAssertEqual(timeline.session(adFree: 1), 1.55, accuracy: 1e-9)
    }

    func testConversionsRoundTripAndNeverLandInsideAnAd() throws {
        let timeline = PlaybackTimeline(map: try syntheticMap())
        for step in 0...29 {
            let adFree = Double(step) / 10
            let session = timeline.session(adFree: adFree)
            XCTAssertNil(timeline.adEnd(at: session), "\(adFree) s landed inside an ad at \(session) s")
            XCTAssertEqual(timeline.adFree(session: session), adFree, accuracy: 1e-6)
        }
    }

    func testATimeInsideAnAdIsTheAdFreeTimeWhereItWasCut() throws {
        let timeline = PlaybackTimeline(map: try syntheticMap())
        XCTAssertEqual(timeline.adFree(session: 1.4), timeline.adFree(session: 1.3), accuracy: 1e-9)
        XCTAssertEqual(timeline.adFree(session: 1.4), timeline.adFree(session: 1.55), accuracy: 1e-9)
        XCTAssertEqual(timeline.adFree(session: 0.1), timeline.adFree(session: 0.3), accuracy: 1e-9)
    }

    func testTheAdsAfterTheOpeningOneAreBoundariesAndTheOpeningOneIsSkippedByTheStart() throws {
        let timeline = PlaybackTimeline(map: try syntheticMap())
        let entries = timeline.entries(for: PlaybackSectionPlan())
        XCTAssertEqual(entries.map(\.action), [.skip, .skip, .skip])
        let boundaries = SectionCursor(entries: entries).boundaries
        XCTAssertEqual(boundaries.count, 2)
        XCTAssertEqual(boundaries.first ?? -1, 1.3, accuracy: 1e-9)
        XCTAssertEqual(boundaries.last ?? -1, 3.55, accuracy: 1e-9)
        // Reaching the start of the mid-roll, even a hair early, is inside it; episode audio is not.
        XCTAssertEqual(try XCTUnwrap(timeline.adEnd(at: 1.299, tolerance: 0.25)), 1.55, accuracy: 1e-9)
        XCTAssertNil(timeline.adEnd(at: 1.0, tolerance: 0.25))
        XCTAssertNil(timeline.adEnd(at: 1.55, tolerance: 0.25))
    }

    func testAdsThatArentSkippedLetTheFileStartAtItsOpeningAd() throws {
        let map = try syntheticMap()
        XCTAssertEqual(PlaybackTimeline(map: map, insertedAds: .skip).session(adFree: 0), 0.3, accuracy: 1e-9)
        for action in [SectionAction.play, .speedUp] {
            let timeline = PlaybackTimeline(map: map, insertedAds: action)
            XCTAssertEqual(timeline.session(adFree: 0), 0)
            XCTAssertEqual(timeline.session(adFree: 1), 1.55, accuracy: 1e-9)
        }
        let play = PlaybackTimeline(map: map, insertedAds: .play)
        XCTAssertTrue(play.entries(for: PlaybackSectionPlan(insertedAds: .play)).isEmpty)
    }

    func testPromotionsAreConvertedToFileSecondsAroundTheAds() throws {
        let timeline = PlaybackTimeline(map: try syntheticMap())
        // The mid-roll is cut in at ad-free 1.0 (file 1.3…1.55): a promotion across the cut spans the ad in the file.
        let plan = PlaybackSectionPlan(
            sections: [PlaybackSection(range: 0.8..<1.2, action: .speedUp)], insertedAds: .play
        )
        let entries = timeline.entries(for: plan)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].range.lowerBound, 1.1, accuracy: 1e-9)
        XCTAssertEqual(entries[0].range.upperBound, 1.75, accuracy: 1e-9)
        XCTAssertEqual(entries[0].action, .speedUp)
    }
}

final class MegaphoneTranscriptTests: XCTestCase {
    func testCuesMoveToTheAdFreeTimelineAndSpeechInsideAdsIsDropped() throws {
        let map = try syntheticMap()
        let document = TranscriptDocument(
            source: .onDevice(engine: "Apple Speech"),
            language: "en",
            segments: [
                TranscriptSegment(start: 0.05, end: 0.25, text: "buy things"),
                TranscriptSegment(start: 0.4, end: 0.9, text: "welcome", speaker: "A"),
                TranscriptSegment(start: 1.2, end: 1.4, text: "and now a word from"),
                TranscriptSegment(start: 1.35, end: 1.5, text: "our sponsor"),
                TranscriptSegment(start: 1.6, end: 1.8, text: "back to it"),
            ],
            createdAt: Date(timeIntervalSince1970: 0)
        )

        let converted = document.onAdFreeTimeline(of: map)

        XCTAssertEqual(converted.segments.map(\.text), ["welcome", "and now a word from", "back to it"])
        XCTAssertEqual(converted.segments[0].start, 0.1, accuracy: 1e-6)
        XCTAssertEqual(converted.segments[0].end, 0.6, accuracy: 1e-6)
        XCTAssertEqual(converted.segments[0].speaker, "A")
        // A cue that runs into an ad ends where the ad was cut out.
        XCTAssertEqual(converted.segments[1].start, 0.9, accuracy: 1e-6)
        XCTAssertEqual(converted.segments[1].end, 1.0, accuracy: 1e-6)
        XCTAssertEqual(converted.segments[2].start, 1.05, accuracy: 1e-6)
        XCTAssertEqual(converted.segments[2].end, 1.25, accuracy: 1e-6)
        XCTAssertEqual(converted.source, document.source)
        XCTAssertEqual(converted.language, "en")
    }
}

@MainActor
final class MegaphonePlaybackTests: XCTestCase {
    private func makeLibrary(enclosures: [URL]) async throws -> (store: LibraryStore, episodes: [EpisodeID]) {
        let store = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let feedID = try await store.followNew(Podcast(
            requestedURL: feedURL,
            effectiveURL: feedURL,
            title: "Show",
            episodes: enclosures.enumerated().map { index, enclosure in
                Episode(guid: "e\(index)", title: "Episode \(index)", enclosureURL: enclosure, duration: 3)
            }
        ))
        return (store, enclosures.indices.map { EpisodeID(feedID: feedID, guid: "e\($0)") })
    }

    private func replacedPosition(_ engine: ManualPlaybackEngine, at index: Int) -> TimeInterval? {
        let replaces = engine.commands.compactMap { command -> TimeInterval? in
            if case let .replace(_, position, _, _) = command { position } else { nil }
        }
        return replaces.indices.contains(index) ? replaces[index] : nil
    }

    func testAMegaphoneStreamIsResolvedFirstAndPlaysItsSessionWithTheMap() async throws {
        let map = try syntheticMap()
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: map)])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)

        controller.playEpisode(episodes[0])

        XCTAssertTrue(engine.items.isEmpty, "the engine gets nothing until the session is known")
        XCTAssertEqual(controller.projection.playback.state, .loading)
        try await eventually("the session item") { engine.items.count == 1 }
        XCTAssertEqual(engine.items[0], PlaybackEngineItem(episodeID: episodes[0], mediaURL: sessionURL(1), adMap: map))
        XCTAssertEqual(probe.calls, [megaphoneEnclosure])

        // The session is kept for the run: playing again doesn't resolve again.
        controller.playEpisode(episodes[0])
        XCTAssertEqual(engine.items.count, 2)
        XCTAssertEqual(engine.items[1].mediaURL, sessionURL(1))
        XCTAssertEqual(probe.calls.count, 1)
    }

    func testAnUnresolvableMegaphoneEnclosurePlaysTheOriginalWithoutAMap() async throws {
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let probe = ResolverProbe([nil])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)

        controller.playEpisode(episodes[0])

        try await eventually("the original enclosure") { engine.items.count == 1 }
        XCTAssertEqual(engine.items[0], PlaybackEngineItem(episodeID: episodes[0], mediaURL: megaphoneEnclosure))
        XCTAssertNil(engine.items[0].adMap)
    }

    func testOtherEnclosuresPlayAtOnceAndAreNeverResolved() async throws {
        let plain = URL(string: "https://example.com/ep.mp3")!
        let (store, episodes) = try await makeLibrary(enclosures: [plain])
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap())])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)

        controller.playEpisode(episodes[0])

        XCTAssertEqual(engine.items, [PlaybackEngineItem(episodeID: episodes[0], mediaURL: plain)])
        XCTAssertTrue(probe.calls.isEmpty)
    }

    func testASeekWhileTheSessionIsBeingFoundMovesTheStartOfTheItem() async throws {
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap())])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)

        controller.playEpisode(episodes[0])
        controller.seek(to: 2)

        try await eventually("the session item") { engine.items.count == 1 }
        XCTAssertEqual(replacedPosition(engine, at: 0), 2)
        XCTAssertFalse(engine.commands.contains { if case .seek = $0 { true } else { false } })
    }

    func testAFailedSessionIsResolvedOnceMoreAndResumesAtTheSameAdFreePosition() async throws {
        let map = try syntheticMap()
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let probe = ResolverProbe([
            MegaphoneSession(sessionURL: sessionURL(1), map: map),
            MegaphoneSession(sessionURL: sessionURL(2), map: map),
            MegaphoneSession(sessionURL: sessionURL(3), map: map),
        ])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)
        controller.playEpisode(episodes[0])
        try await eventually("the first session") { engine.items.count == 1 }
        engine.emitTime(1.2)

        engine.emitFailure()

        try await eventually("the second session") { engine.items.count == 2 }
        XCTAssertEqual(engine.items[1], PlaybackEngineItem(episodeID: episodes[0], mediaURL: sessionURL(2), adMap: map))
        XCTAssertEqual(replacedPosition(engine, at: 1), 1.2)
        XCTAssertNotEqual(controller.projection.playback.state, .failed)

        // Only one more try per started item: the next failure is the listener's to retry.
        engine.emitFailure()
        XCTAssertEqual(controller.projection.playback.state, .failed)
        XCTAssertEqual(probe.calls.count, 2)
        controller.retryPlayback()
        try await eventually("a fresh session after retry") { engine.items.count == 3 }
        XCTAssertEqual(engine.items[2].mediaURL, sessionURL(3))
    }

    func testAFailedSessionThatCannotBeResolvedAgainFailsInsteadOfPlayingUnmapped() async throws {
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap()), nil])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(library: store, engine: engine, resolveMegaphone: probe.resolution)
        controller.playEpisode(episodes[0])
        try await eventually("the first session") { engine.items.count == 1 }

        engine.emitFailure()

        try await eventually("the failure") { controller.projection.playback.state == .failed }
        XCTAssertEqual(engine.items.count, 1)
    }

    func testADownloadPlaysItsFileWithTheMapSavedBesideItAndIsNeverResolved() async throws {
        let map = try syntheticMap()
        let (store, episodes) = try await makeLibrary(enclosures: [megaphoneEnclosure])
        let directory = try makeTemporaryDirectory()
        let service = try DownloadService(
            library: store, directory: directory, sessionConfiguration: .offline, freeBytes: { 1_000_000 }
        )
        addTeardownBlock { @MainActor in service.invalidateSession() }
        let file = directory.appendingPathComponent("files/ep.mp3")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 3850).write(to: file)
        try DownloadFilesystem(rootDirectory: directory, freeBytesProvider: { 1 }).writeAdMap(map, forFileAt: file)
        try await store.recordDownload(episodeID: episodes[0], relativePath: "files/ep.mp3", byteCount: 3850)
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: map)])
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(
            library: store, downloads: service, engine: engine, resolveMegaphone: probe.resolution
        )

        controller.playEpisode(episodes[0])

        XCTAssertEqual(engine.items.count, 1)
        XCTAssertTrue(engine.items[0].mediaURL.isFileURL)
        XCTAssertEqual(engine.items[0].adMap, map)
        XCTAssertTrue(probe.calls.isEmpty)
    }
}

/// Records the URL of every request and never answers, so a transfer stays in flight.
private final class RecordingURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [URL] = []

    static var requested: [URL] { lock.withLock { urls } }
    static func reset() { lock.withLock { urls = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url { Self.lock.withLock { Self.urls.append(url) } }
    }

    override func stopLoading() {}
}

@MainActor
final class MegaphoneDownloadTests: XCTestCase {
    private var directory: URL!

    private func makeEnvironment(
        enclosure: URL, probe: ResolverProbe
    ) async throws -> (store: LibraryStore, episode: StoredEpisode, service: DownloadService) {
        directory = try makeTemporaryDirectory()
        RecordingURLProtocol.reset()
        let store = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let feedID = try await store.followNew(Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Show",
            episodes: [Episode(guid: "e0", title: "Episode", enclosureURL: enclosure, duration: 3)]
        ))
        let episode = try XCTUnwrap(store.episode(id: EpisodeID(feedID: feedID, guid: "e0")))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        let service = try DownloadService(
            library: store, directory: directory.appendingPathComponent("downloads", isDirectory: true),
            sessionConfiguration: configuration, freeBytes: { 1_000_000 }, resolveMegaphone: probe.resolution
        )
        addTeardownBlock { @MainActor in service.invalidateSession() }
        return (store, episode, service)
    }

    func testAMegaphoneEnclosureIsResolvedAndTheSessionIsWhatDownloads() async throws {
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap())])
        let (_, episode, service) = try await makeEnvironment(enclosure: megaphoneEnclosure, probe: probe)

        service.start(episode)

        XCTAssertEqual(service.items[episode.id]?.state, .queued)
        try await eventually("the transfer") { RecordingURLProtocol.requested == [sessionURL(1)] }
        XCTAssertEqual(probe.calls, [megaphoneEnclosure])
        XCTAssertEqual(service.items[episode.id]?.state, .downloading(progress: 0))
        service.cancel(episode.id)
    }

    func testAnUnresolvableEnclosureDownloadsAsItAlwaysDid() async throws {
        let probe = ResolverProbe([nil])
        let (_, episode, service) = try await makeEnvironment(enclosure: megaphoneEnclosure, probe: probe)

        service.start(episode)

        try await eventually("the transfer") { RecordingURLProtocol.requested == [megaphoneEnclosure] }
        XCTAssertEqual(service.items[episode.id]?.state, .downloading(progress: 0))
        service.cancel(episode.id)
    }

    func testOtherEnclosuresStartAtOnceWithoutResolving() async throws {
        let plain = URL(string: "https://example.com/ep.mp3")!
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap())])
        let (_, episode, service) = try await makeEnvironment(enclosure: plain, probe: probe)

        service.start(episode)

        XCTAssertEqual(service.items[episode.id]?.state, .downloading(progress: 0))
        XCTAssertTrue(probe.calls.isEmpty)
        service.cancel(episode.id)
    }

    func testCancellingWhileResolvingStartsNoTransfer() async throws {
        let probe = ResolverProbe([MegaphoneSession(sessionURL: sessionURL(1), map: try syntheticMap())])
        let (_, episode, service) = try await makeEnvironment(enclosure: megaphoneEnclosure, probe: probe)

        service.start(episode)
        service.cancel(episode.id)

        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(RecordingURLProtocol.requested.isEmpty)
        XCTAssertEqual(service.items[episode.id]?.state, .cancelled)
    }

    func testTheMapOfADownloadedSessionIsSavedBesideTheFileAndRemovedWithIt() async throws {
        let map = try syntheticMap()
        let probe = ResolverProbe([])
        let (_, episode, service) = try await makeEnvironment(enclosure: megaphoneEnclosure, probe: probe)
        let task = makeOfflineSession().downloadTask(with: sessionURL(1))
        task.taskDescription = DownloadService.taskDescription(for: episode.id, map: map)
        service.restore(tasks: [task])
        let staged = directory.appendingPathComponent("downloads/staging/session.part")
        try Data(count: 3850).write(to: staged)

        await service.receiveFinished(episodeID: episode.id, task: task, stagedURL: staged, bytesExpected: 3850)

        let file = try XCTUnwrap(service.localURL(for: episode.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: DownloadFilesystem.adMapURL(forFileAt: file).path))
        XCTAssertEqual(service.megaphoneMap(for: episode.id), map)
        XCTAssertTrue(service.unreferencedFiles.isEmpty, "the sidecar belongs to its file")

        await service.remove(episode.id)

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: DownloadFilesystem.adMapURL(forFileAt: file).path))
        XCTAssertNil(service.megaphoneMap(for: episode.id))
    }

    func testAFileThatIsNotTheSessionItsMapDescribesIsSavedWithoutOne() async throws {
        let probe = ResolverProbe([])
        let (_, episode, service) = try await makeEnvironment(enclosure: megaphoneEnclosure, probe: probe)
        let task = makeOfflineSession().downloadTask(with: sessionURL(1))
        task.taskDescription = DownloadService.taskDescription(for: episode.id, map: try syntheticMap())
        service.restore(tasks: [task])
        let staged = directory.appendingPathComponent("downloads/staging/other.part")
        try Data(count: 10).write(to: staged)

        await service.receiveFinished(episodeID: episode.id, task: task, stagedURL: staged, bytesExpected: 10)

        XCTAssertNotNil(service.localURL(for: episode.id))
        XCTAssertNil(service.megaphoneMap(for: episode.id))
    }

    func testTheMapSurvivesInTheTransfersTaskDescription() throws {
        let map = try syntheticMap()
        let episodeID = EpisodeID(feedID: FeedID(rawValue: "feed"), guid: "e0")
        let description = DownloadService.taskDescription(for: episodeID, map: map)

        XCTAssertEqual(DownloadService.episodeID(from: description), episodeID)
        XCTAssertEqual(DownloadService.megaphoneMap(from: description), map)
        XCTAssertNil(DownloadService.megaphoneMap(from: DownloadService.taskDescription(for: episodeID)))
    }
}
