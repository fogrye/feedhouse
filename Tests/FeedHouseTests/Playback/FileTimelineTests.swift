import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

private let enclosure = URL(string: "https://proxy.example.com/e/e0.mp3")!
private let segmentsURL = URL(string: "https://proxy.example.com/segments/e0.json")!
private let feedAddress = "https://example.com/feed.xml"
private let segmentsJSON = """
{"version":"1.0","segments":[
  {"start":100,"end":160,"kind":"hostReadAd","confidence":0.9},
  {"start":300,"end":330,"kind":"selfPromotion","confidence":0.7}
]}
"""

private func storedEpisode(fileTimelineSize: Int64?, download: DownloadMetadata? = nil) -> StoredEpisode {
    StoredEpisode(
        id: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: "e0"),
        title: "e0", author: nil, enclosureURL: enclosure, publicationDate: nil, duration: nil, artworkURL: nil,
        progress: 0, listening: ListeningState(passID: UUID()), controlRevision: 0, lastListenedAt: nil,
        download: download, chaptersData: nil, fileTimelineSize: fileTimelineSize
    )
}

private func response(status: Int, headers: [String: String]) -> HTTPURLResponse {
    HTTPURLResponse(url: enclosure, statusCode: status, httpVersion: nil, headerFields: headers)!
}

/// The rule: an episode timed on a file uses its timed artifacts only for audio of exactly that length.
final class FileTimelineCheckTests: XCTestCase {
    func testAnEpisodeOnTheAdFreeTimelineMatchesWhateverTheAudioIs() {
        let episode = storedEpisode(fileTimelineSize: nil)
        XCTAssertEqual(episode.timelineCheck(audioBytes: nil), .matches)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 12), .matches)
    }

    func testAnEpisodeTimedOnAFileNeedsAudioOfExactlyThatLength() {
        let episode = storedEpisode(fileTimelineSize: 1_000)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 1_000), .matches)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 1_001), .mismatch)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 999), .mismatch)
        XCTAssertEqual(episode.timelineCheck(audioBytes: nil), .pending)
        XCTAssertFalse(TimelineCheck.pending.allowsTimedArtifacts)
        XCTAssertFalse(TimelineCheck.mismatch.allowsTimedArtifacts)
        XCTAssertTrue(TimelineCheck.matches.allowsTimedArtifacts)
    }

    func testATimelineTheAppCannotCheckMatchesNothing() {
        let episode = storedEpisode(fileTimelineSize: 0)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 0), .mismatch)
        XCTAssertEqual(episode.timelineCheck(audioBytes: 1_000), .mismatch)
    }

    func testTheUpdatesFieldsBecomeTheStoredTimeline() throws {
        func decoded(_ fields: String) throws -> ProxyEpisodeArtifacts {
            try JSONDecoder().decode(
                ProxyEpisodeArtifacts.self, from: Data(#"{"feed":"https://p.example/f.xml"\#(fields)}"#.utf8)
            )
        }
        XCTAssertNil(try decoded("").fileTimelineSize, "an older server says nothing: ad-free")
        XCTAssertNil(try decoded(#","timeline":"ad_free""#).fileTimelineSize)
        XCTAssertNil(try decoded(#","timeline":"ad_free","size":5"#).fileTimelineSize)
        XCTAssertEqual(try decoded(#","timeline":"file","size":48123456"#).fileTimelineSize, 48_123_456)
        XCTAssertEqual(try decoded(#","timeline":"file""#).fileTimelineSize, 0)
        XCTAssertEqual(try decoded(#","timeline":"file","size":"big""#).fileTimelineSize, 0)
        XCTAssertEqual(try decoded(#","timeline":"file","size":-4"#).fileTimelineSize, 0)
        XCTAssertEqual(try decoded(#","timeline":"warp","size":10"#).fileTimelineSize, 0, "an unknown timeline")
    }
}

final class StreamSizesTests: XCTestCase {
    func testTheTotalComesFromContentRangeOfAPartialAnswerOrContentLengthOfAFullOne() {
        XCTAssertEqual(StreamSizeProbes.totalBytes(of: response(status: 206, headers: ["Content-Range": "bytes 0-0/48123456"])), 48_123_456)
        XCTAssertNil(StreamSizeProbes.totalBytes(of: response(status: 206, headers: ["Content-Range": "bytes 0-0/*"])))
        XCTAssertNil(StreamSizeProbes.totalBytes(of: response(status: 206, headers: [:])))
        XCTAssertEqual(StreamSizeProbes.totalBytes(of: response(status: 200, headers: ["Content-Length": "1000"])), 1_000)
        XCTAssertNil(StreamSizeProbes.totalBytes(of: response(status: 200, headers: ["Content-Length": "0"])))
        XCTAssertNil(StreamSizeProbes.totalBytes(of: response(status: 404, headers: ["Content-Length": "1000"])))
        XCTAssertNil(StreamSizeProbes.totalBytes(of: response(status: 416, headers: ["Content-Range": "bytes */1000"])))
    }

    @MainActor
    func testADownloadIsMeasuredByItsFileAndAStreamByItsProbe() async {
        let sizes = StreamSizes(probe: { _ in StreamSize(bytes: 1_000, finalURL: nil) })
        let streamed = storedEpisode(fileTimelineSize: 1_000)
        XCTAssertEqual(sizes.check(streamed), .pending, "not probed yet")
        await sizes.prepare(streamed)
        XCTAssertEqual(sizes.check(streamed), .matches)
        XCTAssertEqual(sizes.check(storedEpisode(fileTimelineSize: 1_001)), .mismatch)

        let local = DownloadMetadata(relativePath: "files/a.mp3", byteCount: 2_000)
        XCTAssertEqual(sizes.check(storedEpisode(fileTimelineSize: 2_000, download: local)), .matches)
        XCTAssertEqual(sizes.check(storedEpisode(fileTimelineSize: 1_000, download: local)), .mismatch,
                       "the download is what plays, not the stream")
        XCTAssertEqual(sizes.check(storedEpisode(fileTimelineSize: nil)), .matches)
    }

    @MainActor
    func testOnlyEpisodesTimedOnAFileAreProbedAndOnlyOnceWhileInFlight() async {
        let probe = CountingProbe(answers: [1_000])
        let sizes = StreamSizes(probe: probe.run)
        await sizes.prepare(storedEpisode(fileTimelineSize: nil))
        await sizes.prepare(storedEpisode(
            fileTimelineSize: 1_000, download: DownloadMetadata(relativePath: "a.mp3", byteCount: 1_000)
        ))
        XCTAssertEqual(probe.count, 0)

        async let first = sizes.resolve(enclosure)
        async let second = sizes.resolve(enclosure)
        let results = await [first, second]
        XCTAssertEqual(results, [1_000, 1_000])
        XCTAssertEqual(probe.count, 1)
        _ = await sizes.resolve(enclosure)
        XCTAssertEqual(probe.count, 1, "a known length isn't asked again")
    }

    @MainActor
    func testAFailedProbeIsNotRememberedSoTheNextAskTriesAgain() async {
        let probe = CountingProbe(answers: [nil, 1_000])
        let sizes = StreamSizes(probe: probe.run)
        let failed = await sizes.resolve(enclosure)
        XCTAssertNil(failed)
        XCTAssertNil(sizes.bytes(of: enclosure))
        let found = await sizes.resolve(enclosure)
        XCTAssertEqual(found, 1_000)
        XCTAssertEqual(probe.count, 2)
    }
}

/// Answers each probe with the next of `answers` (the last repeats), after an optional delay.
private final class CountingProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let answers: [Int64?]
    private let delay: Duration
    private let finalURL: URL?
    private var asked = 0

    init(answers: [Int64?], delay: Duration = .milliseconds(20), finalURL: URL? = nil) {
        self.answers = answers
        self.delay = delay
        self.finalURL = finalURL
    }

    var count: Int { lock.withLock { asked } }

    var run: StreamSizeProbe {
        { [self] _ in
            let answer = lock.withLock { () -> Int64? in
                asked += 1
                return answers[min(asked, answers.count) - 1]
            }
            try? await Task.sleep(for: delay)
            return answer.map { StreamSize(bytes: $0, finalURL: finalURL) }
        }
    }
}

/// Answers the segments request from a fixed body and records it.
private final class TimelineStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var urls: [URL] = []

    static var requested: [URL] { lock.withLock { urls } }
    static func reset() { lock.withLock { urls = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.withLock { Self.urls.append(url) }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(segmentsJSON.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Chapters and segments of an episode timed on a file reach the player only for audio of exactly that length.
@MainActor
final class FileTimelinePlaybackTests: XCTestCase {
    private struct Environment {
        let controller: PlaybackController
        let engine: ManualPlaybackEngine
        let library: LibraryStore
        let episode: EpisodeID
    }

    private let chapters = [Chapter(title: "Intro", startTime: 0), Chapter(title: "Main", startTime: 60)]
    private var reports: [TimelineMismatch] = []

    override func setUp() {
        super.setUp()
        TimelineStubProtocol.reset()
        reports = []
    }

    private func recordReports(_ environment: Environment) {
        environment.controller.onTimelineMismatch = { [unowned self] in reports.append($0) }
    }

    private func announce(_ library: LibraryStore, timeline: String?, size: Int64? = nil) async throws {
        _ = try await library.applyProxyArtifacts([
            ProxyEpisodeArtifacts(feed: feedAddress, guid: "e0", timeline: timeline, size: size)
        ])
    }

    /// One episode with inline chapters and a segments URL. `downloadBytes` puts a file of that length on disk as the
    /// episode's download; without it the episode streams and `probe` answers for the stream.
    private func makeEnvironment(
        timeline: String?, size: Int64? = nil, downloadBytes: Int? = nil, probe: @escaping StreamSizeProbe
    ) async throws -> Environment {
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: feedAddress)!
        let feedID = try await library.followNew(Podcast(
            requestedURL: feedURL, effectiveURL: feedURL, title: "Show",
            episodes: [Episode(
                guid: "e0", title: "Episode", enclosureURL: enclosure, duration: 600,
                chapters: chapters, segmentsURL: segmentsURL
            )]
        ))
        let episode = EpisodeID(feedID: feedID, guid: "e0")
        if timeline != nil { try await announce(library, timeline: timeline, size: size) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TimelineStubProtocol.self]
        let segments = SegmentStore(session: URLSession(configuration: configuration), directory: try makeTemporaryDirectory())
        var service: DownloadService?
        if let downloadBytes {
            let directory = try makeTemporaryDirectory()
            let downloads = try DownloadService(
                library: library, directory: directory, sessionConfiguration: .offline, freeBytes: { 1_000_000 }
            )
            addTeardownBlock { @MainActor in downloads.invalidateSession() }
            let file = directory.appendingPathComponent("files/ep.mp3")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: downloadBytes).write(to: file)
            try await library.recordDownload(episodeID: episode, relativePath: "files/ep.mp3", byteCount: Int64(downloadBytes))
            service = downloads
        }
        let engine = ManualPlaybackEngine()
        let controller = PlaybackController(
            library: library, downloads: service, engine: engine, segmentStore: segments,
            streamSizes: StreamSizes(probe: probe), defaults: try makeIsolatedDefaults()
        )
        return Environment(controller: controller, engine: engine, library: library, episode: episode)
    }

    private func chapterTitles(_ environment: Environment) -> [String] {
        environment.controller.projection.prepared?.chapters.map(\.title) ?? []
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            guard Date() < deadline else { return XCTFail("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Long enough for a probe or fetch that was going to happen to have happened.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(150))
    }

    func testAnEpisodeOnTheAdFreeTimelineGetsItsArtifactsAtOnceAndNothingIsProbed() async throws {
        for timeline in [nil, "ad_free"] {
            TimelineStubProtocol.reset()
            let probe = CountingProbe(answers: [42])
            let environment = try await makeEnvironment(timeline: timeline, probe: probe.run)

            environment.controller.playEpisode(environment.episode)

            XCTAssertEqual(chapterTitles(environment), ["Intro", "Main"], "timeline \(timeline ?? "missing")")
            try await waitUntil("the sections") { !environment.engine.sectionUpdates.isEmpty }
            XCTAssertEqual(environment.engine.sectionUpdates[0].sections.map(\.range), [100..<160, 300..<330])
            XCTAssertEqual(probe.count, 0)
        }
    }

    func testAStreamOfExactlyTheTimedLengthGetsItsArtifactsOnceTheLengthIsKnown() async throws {
        let probe = CountingProbe(answers: [48_123_456])
        let environment = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: probe.run)

        environment.controller.playEpisode(environment.episode)

        XCTAssertTrue(chapterTitles(environment).isEmpty, "nothing timed applies until the length is known")
        XCTAssertTrue(environment.engine.items[0].sections.isEmpty)
        XCTAssertTrue(TimelineStubProtocol.requested.isEmpty, "segments aren't even fetched")
        try await waitUntil("the chapters") { self.chapterTitles(environment) == ["Intro", "Main"] }
        try await waitUntil("the sections") { !environment.engine.sectionUpdates.isEmpty }
        XCTAssertEqual(environment.engine.sectionUpdates[0].sections.map(\.range), [100..<160, 300..<330])
        XCTAssertEqual(environment.engine.items.count, 1, "the item isn't replaced")
        XCTAssertEqual(probe.count, 1)
    }

    func testAStreamOfAnotherLengthGetsNoChaptersAndNoSegments() async throws {
        let probe = CountingProbe(answers: [48_123_457])
        let environment = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: probe.run)

        environment.controller.playEpisode(environment.episode)
        try await waitUntil("the probe") { probe.count == 1 }
        try await settle()

        XCTAssertTrue(chapterTitles(environment).isEmpty)
        XCTAssertTrue(environment.engine.items[0].sections.isEmpty)
        XCTAssertTrue(environment.engine.sectionUpdates.isEmpty)
        XCTAssertTrue(TimelineStubProtocol.requested.isEmpty)
    }

    func testAStreamWhoseLengthCannotBeFoundGetsNothingTimed() async throws {
        let probe = CountingProbe(answers: [nil])
        let environment = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: probe.run)

        environment.controller.playEpisode(environment.episode)
        try await waitUntil("the probe") { probe.count == 1 }
        try await settle()

        XCTAssertTrue(chapterTitles(environment).isEmpty)
        XCTAssertTrue(environment.engine.sectionUpdates.isEmpty)
    }

    func testADownloadIsMeasuredOnDiskWithoutAnyProbe() async throws {
        let probe = CountingProbe(answers: [1])
        let matching = try await makeEnvironment(timeline: "file", size: 3_000, downloadBytes: 3_000, probe: probe.run)

        matching.controller.playEpisode(matching.episode)

        XCTAssertTrue(matching.engine.items[0].mediaURL.isFileURL)
        XCTAssertEqual(chapterTitles(matching), ["Intro", "Main"])
        try await waitUntil("the sections") { !matching.engine.sectionUpdates.isEmpty }

        TimelineStubProtocol.reset()
        let other = try await makeEnvironment(timeline: "file", size: 3_000, downloadBytes: 3_001, probe: probe.run)
        other.controller.playEpisode(other.episode)
        try await settle()

        XCTAssertTrue(other.engine.items[0].mediaURL.isFileURL)
        XCTAssertTrue(chapterTitles(other).isEmpty)
        XCTAssertTrue(other.engine.sectionUpdates.isEmpty)
        XCTAssertTrue(TimelineStubProtocol.requested.isEmpty)
        XCTAssertEqual(probe.count, 0)
    }

    func testAStreamOfAnotherLengthIsReportedWithItsLengthAndFinalAddress() async throws {
        let cdn = URL(string: "https://cdn.example.com/e0.mp3")
        let probe = CountingProbe(answers: [48_123_457], finalURL: cdn)
        let environment = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: probe.run)
        recordReports(environment)

        environment.controller.playEpisode(environment.episode)
        XCTAssertTrue(reports.isEmpty, "nothing is known until the length is")
        try await waitUntil("the report") { !self.reports.isEmpty }

        XCTAssertEqual(reports, [TimelineMismatch(
            episodeID: environment.episode, size: 48_123_457, source: .stream, url: cdn
        )])
    }

    func testADownloadOfAnotherLengthIsReportedAsADownloadWithNoAddress() async throws {
        let probe = CountingProbe(answers: [1])
        let environment = try await makeEnvironment(timeline: "file", size: 3_000, downloadBytes: 3_001, probe: probe.run)
        recordReports(environment)

        environment.controller.playEpisode(environment.episode)

        XCTAssertEqual(reports, [TimelineMismatch(
            episodeID: environment.episode, size: 3_001, source: .download, url: nil
        )])
    }

    func testNothingIsReportedOnAMatchAnUnknownLengthOrTheAdFreeTimeline() async throws {
        let matching = CountingProbe(answers: [48_123_456])
        let stream = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: matching.run)
        recordReports(stream)
        stream.controller.playEpisode(stream.episode)
        try await waitUntil("the probe") { matching.count == 1 }

        let unknown = CountingProbe(answers: [nil])
        let lost = try await makeEnvironment(timeline: "file", size: 48_123_456, probe: unknown.run)
        recordReports(lost)
        lost.controller.playEpisode(lost.episode)
        try await waitUntil("the probe") { unknown.count == 1 }

        let adFree = CountingProbe(answers: [5])
        let free = try await makeEnvironment(timeline: "ad_free", probe: adFree.run)
        recordReports(free)
        free.controller.playEpisode(free.episode)

        let download = try await makeEnvironment(timeline: "file", size: 3_000, downloadBytes: 3_000, probe: adFree.run)
        recordReports(download)
        download.controller.playEpisode(download.episode)
        try await settle()

        XCTAssertTrue(reports.isEmpty)
    }

    func testAnUpdateThatTimesAPlayingEpisodeOnAFileDropsItsArtifactsAndAnotherRestoresThem() async throws {
        let probe = CountingProbe(answers: [999])
        let environment = try await makeEnvironment(timeline: nil, probe: probe.run)
        environment.controller.playEpisode(environment.episode)
        XCTAssertEqual(chapterTitles(environment), ["Intro", "Main"])
        try await waitUntil("the sections") { !environment.engine.sectionUpdates.isEmpty }

        // The proxy says the times belong to a 1000-byte file; the stream is 999 bytes.
        try await announce(environment.library, timeline: "file", size: 1_000)
        try await waitUntil("the chapters to go") { self.chapterTitles(environment).isEmpty }
        try await waitUntil("the sections to go") { environment.engine.sectionUpdates.last?.sections.isEmpty == true }
        XCTAssertEqual(environment.engine.items.count, 1)

        // Then the file it describes is the one that plays.
        try await announce(environment.library, timeline: "file", size: 999)
        try await waitUntil("the chapters to return") { self.chapterTitles(environment) == ["Intro", "Main"] }
        try await waitUntil("the sections to return") { environment.engine.sectionUpdates.last?.sections.isEmpty == false }

        try await announce(environment.library, timeline: "file", size: 1_000)
        try await waitUntil("the chapters to go again") { self.chapterTitles(environment).isEmpty }
        try await announce(environment.library, timeline: "ad_free")
        try await waitUntil("the ad-free timeline") { self.chapterTitles(environment) == ["Intro", "Main"] }
    }
}
