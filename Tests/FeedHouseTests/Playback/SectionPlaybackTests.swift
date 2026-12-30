import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

private let segmentsURL = URL(string: "https://feeds.example.com/segments/e0.json")!
private let segmentsJSON = """
{"version":"1.0","segments":[
  {"start":100,"end":160,"kind":"hostReadAd","confidence":0.9},
  {"start":0,"end":10,"kind":"intro","confidence":0.8},
  {"start":300,"end":330,"kind":"selfPromotion","confidence":0.7}
]}
"""

private func entry(_ start: TimeInterval, _ end: TimeInterval, _ action: SectionAction) -> SectionCursor.Entry {
    SectionCursor.Entry(range: start..<end, action: action)
}

/// What decides skip, speed-up and restore, with no player.
final class SectionCursorTests: XCTestCase {
    func testASkipSectionIsSkippedToItsEndWhenPlaybackReachesIt() {
        var cursor = SectionCursor(entries: [entry(100, 160, .skip)])
        XCTAssertEqual(cursor.boundaries, [100])
        XCTAssertEqual(cursor.reached(at: 100.02), SectionCursor.Reaction(skipTo: 160, speedUp: false))
    }

    func testASpeedUpSectionSpeedsUpAtItsStartAndRestoresAtItsEnd() {
        var cursor = SectionCursor(entries: [entry(100, 160, .speedUp)])
        XCTAssertEqual(cursor.boundaries, [100, 160])
        XCTAssertEqual(cursor.reached(at: 100.02), SectionCursor.Reaction(skipTo: nil, speedUp: true))
        XCTAssertEqual(cursor.reached(at: 160.02), .none)
    }

    func testABoundaryThatComesAHairEarlyOrLateStillDoesTheRightThing() {
        var cursor = SectionCursor(entries: [entry(100, 160, .speedUp), entry(200, 230, .skip)])
        XCTAssertTrue(cursor.reached(at: 99.9).speedUp)
        XCTAssertFalse(cursor.reached(at: 159.9).speedUp, "the end boundary, a hair early, is the end")
        XCTAssertEqual(cursor.reached(at: 199.9).skipTo, 230)
    }

    func testASeekThatLandsInsideASkipSectionIsRespected() {
        var cursor = SectionCursor(entries: [entry(100, 160, .skip)])
        XCTAssertEqual(cursor.landed(at: 120), .none)
        // The boundary of the section the listener is already in does nothing...
        XCTAssertEqual(cursor.reached(at: 120.5), .none)
        // ...until a seek lands elsewhere; reaching the section again then skips it.
        XCTAssertEqual(cursor.landed(at: 50), .none)
        XCTAssertEqual(cursor.reached(at: 100.01).skipTo, 160)
    }

    func testASeekThatLandsInsideASpeedUpSectionDoesNotSpeedItUp() {
        var cursor = SectionCursor(entries: [entry(100, 160, .speedUp)])
        XCTAssertEqual(cursor.landed(at: 120), .none)
        XCTAssertEqual(cursor.reached(at: 160.02), .none)
        // Back in front of it, playback speeds up again on arrival.
        XCTAssertEqual(cursor.landed(at: 90), .none)
        XCTAssertTrue(cursor.reached(at: 100.01).speedUp)
    }

    func testASeekOutOfASpeedUpSectionRestoresTheRate() {
        var cursor = SectionCursor(entries: [entry(100, 160, .speedUp)])
        XCTAssertTrue(cursor.reached(at: 100.01).speedUp)
        XCTAssertFalse(cursor.landed(at: 20).speedUp)
    }

    func testSkipsFollowOnWhereOneSectionEndsAtTheNext() {
        var cursor = SectionCursor(entries: [entry(130, 160, .skip), entry(100, 130, .skip)])
        XCTAssertEqual(cursor.reached(at: 100).skipTo, 160)
    }

    func testASkipThatEndsInASpeedUpSectionSpeedsUpThere() {
        var cursor = SectionCursor(entries: [entry(100, 110, .skip), entry(105, 200, .speedUp), entry(300, 310, .skip)])
        XCTAssertEqual(cursor.reached(at: 100), SectionCursor.Reaction(skipTo: 110, speedUp: true))
    }

    func testTheStartOfTheFileIsAnArrivalNotAChoice() {
        var cursor = SectionCursor(entries: [entry(0, 30, .speedUp), entry(100, 130, .skip)])
        XCTAssertEqual(cursor.boundaries, [30, 100], "nothing can be reached at 0")
        XCTAssertTrue(cursor.landed(at: 0).speedUp)
        XCTAssertFalse(cursor.landed(at: 5).speedUp, "a seek into the opening section is the listener's own")
    }

    func testPlayAndEmptySectionsAreNeverActedOn() {
        var cursor = SectionCursor(entries: [entry(100, 160, .play), entry(200, 200, .skip)])
        XCTAssertTrue(cursor.entries.isEmpty)
        XCTAssertTrue(cursor.boundaries.isEmpty)
        XCTAssertEqual(cursor.reached(at: 100), .none)
    }

    func testOutsideEverySectionNothingHappens() {
        var cursor = SectionCursor(entries: [entry(100, 160, .skip), entry(200, 260, .speedUp)])
        XCTAssertEqual(cursor.reached(at: 170), .none)
        XCTAssertEqual(cursor.reached(at: 270), .none)
    }
}

/// Records the URL of every request and answers from a table.
private final class SegmentStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [URL: (status: Int, body: Data)] = [:]
    nonisolated(unsafe) private static var urls: [URL] = []

    static var requested: [URL] { lock.withLock { urls } }

    static func reset() {
        lock.withLock {
            responses = [:]
            urls = []
        }
    }

    static func respond(to url: URL, status: Int = 200, body: String) {
        lock.withLock { responses[url] = (status, Data(body.utf8)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = Self.lock.withLock { () -> (status: Int, body: Data)? in
            Self.urls.append(url)
            return Self.responses[url]
        }
        guard let response, let http = HTTPURLResponse(
            url: url, statusCode: response.status, httpVersion: nil, headerFields: nil
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SegmentStubProtocol.self]
    return URLSession(configuration: configuration)
}

@MainActor
private func waitUntil(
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

private func storedEpisode(guid: String, segments: URL?) -> StoredEpisode {
    StoredEpisode(
        id: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: guid),
        title: guid,
        author: nil,
        enclosureURL: URL(string: "https://example.com/\(guid).mp3")!,
        publicationDate: nil,
        duration: nil,
        artworkURL: nil,
        progress: 0,
        listening: ListeningState(passID: UUID()),
        controlRevision: 0,
        lastListenedAt: nil,
        download: nil,
        chaptersData: nil,
        segmentsURL: segments
    )
}

final class SegmentStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try makeTemporaryDirectory()
        SegmentStubProtocol.reset()
    }

    @MainActor
    private func makeStore() -> SegmentStore {
        SegmentStore(session: stubSession(), directory: directory)
    }

    @MainActor
    func testAnEpisodeWithoutASegmentsURLHasNoSegmentsAndAsksNothing() async {
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", segments: nil)

        let segments = await store.segments(for: episode)

        XCTAssertTrue(segments.isEmpty)
        XCTAssertNil(store.cachedSegments(for: episode))
        XCTAssertTrue(SegmentStubProtocol.requested.isEmpty)
    }

    @MainActor
    func testSegmentsAreFetchedOncePerRun() async {
        SegmentStubProtocol.respond(to: segmentsURL, body: segmentsJSON)
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", segments: segmentsURL)
        XCTAssertNil(store.cachedSegments(for: episode))

        let first = await store.segments(for: episode)
        let second = await store.segments(for: episode)

        XCTAssertEqual(first.map(\.kind), [.intro, .hostReadAd, .selfPromotion])
        XCTAssertEqual(second, first)
        XCTAssertEqual(store.cachedSegments(for: episode), first)
        XCTAssertEqual(SegmentStubProtocol.requested, [segmentsURL])
    }

    @MainActor
    func testTheFetchedJSONIsKeptForTheNextRunAndUsedWhenTheNetworkFails() async {
        SegmentStubProtocol.respond(to: segmentsURL, body: segmentsJSON)
        let episode = storedEpisode(guid: "e0", segments: segmentsURL)
        let fetched = await makeStore().segments(for: episode)

        // A later run knows them before asking anyone, and keeps them when the server can't answer.
        SegmentStubProtocol.respond(to: segmentsURL, status: 503, body: "")
        let laterRun = makeStore()
        XCTAssertEqual(laterRun.cachedSegments(for: episode), fetched)
        let afterFailure = await laterRun.segments(for: episode)
        XCTAssertEqual(afterFailure, fetched)
    }

    @MainActor
    func testAChangedURLIsFetchedAgainAndTheOldCopyIsNotUsedForIt() async {
        let moved = URL(string: "https://feeds.example.com/segments/e0-v2.json")!
        SegmentStubProtocol.respond(to: segmentsURL, body: segmentsJSON)
        SegmentStubProtocol.respond(
            to: moved, body: #"{"version":"1.0","segments":[{"start":5,"end":50,"kind":"outro","confidence":1}]}"#
        )
        let store = makeStore()
        _ = await store.segments(for: storedEpisode(guid: "e0", segments: segmentsURL))
        let newEpisode = storedEpisode(guid: "e0", segments: moved)
        XCTAssertNil(store.cachedSegments(for: newEpisode))

        let segments = await store.segments(for: newEpisode)

        XCTAssertEqual(segments.map(\.kind), [.outro])
        XCTAssertEqual(SegmentStubProtocol.requested, [segmentsURL, moved])
    }

    @MainActor
    func testFailuresGiveNoSegmentsAndAreTriedAgainNextTime() async {
        let store = makeStore()
        let episode = storedEpisode(guid: "e0", segments: segmentsURL)

        // Nothing answers, then a server error, then something that isn't the JSON.
        var segments = await store.segments(for: episode)
        XCTAssertTrue(segments.isEmpty)
        SegmentStubProtocol.respond(to: segmentsURL, status: 404, body: "{}")
        segments = await store.segments(for: episode)
        XCTAssertTrue(segments.isEmpty)
        SegmentStubProtocol.respond(to: segmentsURL, body: "<html>not json</html>")
        segments = await store.segments(for: episode)
        XCTAssertTrue(segments.isEmpty)
        XCTAssertNil(store.cachedSegments(for: episode))

        SegmentStubProtocol.respond(to: segmentsURL, body: segmentsJSON)
        segments = await store.segments(for: episode)
        XCTAssertEqual(segments.count, 3)
        XCTAssertEqual(SegmentStubProtocol.requested.count, 4)
    }
}

/// Segments and the listener's settings reach the engine through the controller.
final class SectionPlaybackWiringTests: XCTestCase {
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUpWithError() throws {
        defaults = try makeIsolatedDefaults()
        directory = try makeTemporaryDirectory()
        SegmentStubProtocol.reset()
        SegmentStubProtocol.respond(to: segmentsURL, body: segmentsJSON)
    }

    @MainActor
    private func makeEnvironment(
        episodeSegments: URL? = segmentsURL
    ) async throws -> (
        controller: PlaybackController, engine: ManualPlaybackEngine, episode: EpisodeID, store: SegmentStore,
        library: LibraryStore
    ) {
        let library = try await LibraryStore.open(inMemory: true)
        let feedURL = URL(string: "https://example.com/feed.xml")!
        let feedID = try await library.followNew(Podcast(
            requestedURL: feedURL,
            effectiveURL: feedURL,
            title: "Show",
            episodes: [Episode(
                guid: "e0", title: "Episode", enclosureURL: URL(string: "https://example.com/e0.mp3")!,
                duration: 600, segmentsURL: episodeSegments
            )]
        ))
        let engine = ManualPlaybackEngine()
        let store = SegmentStore(session: stubSession(), directory: directory)
        let controller = PlaybackController(library: library, engine: engine, segmentStore: store, defaults: defaults)
        return (controller, engine, EpisodeID(feedID: feedID, guid: "e0"), store, library)
    }

    @MainActor
    func testPromotionsAreHandedToTheEngineOnceTheyAreFetchedWithoutRestartingPlayback() async throws {
        let (controller, engine, episode, _, _) = try await makeEnvironment()

        controller.playEpisode(episode)

        XCTAssertEqual(engine.items.count, 1)
        XCTAssertTrue(engine.items[0].sections.isEmpty, "nothing is known until the fetch answers")
        try await waitUntil("the sections") { !engine.sectionUpdates.isEmpty }
        XCTAssertEqual(engine.items.count, 1, "the item isn't replaced")
        XCTAssertEqual(engine.sectionUpdates.count, 1)
        // Promotions only (intro stays content), merged per action; the defaults speed them up at 2×.
        XCTAssertEqual(engine.sectionUpdates[0], PlaybackSectionPlan(
            sections: [
                PlaybackSection(range: 100..<160, action: .speedUp),
                PlaybackSection(range: 300..<330, action: .speedUp),
            ],
            insertedAds: .skip,
            speedUpRate: 2
        ))
    }

    /// The 600 s episode has 90 s of promotions; Up Next learns of them without playing it.
    @MainActor
    func testUpNextLengthsLeaveOutWhatPromotionsSave() async throws {
        let (controller, _, id, store, library) = try await makeEnvironment()
        let savings = SectionSavings(
            library: library, segmentStore: store, streamSizes: StreamSizes(probe: { _ in nil }), defaults: defaults
        )
        let planner = UpNextPlanner(groups: GroupLibrary(defaults: defaults), library: library, savings: savings)
        let player = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        planner.attach(player: player, controller: controller)
        let episode = try XCTUnwrap(library.episode(id: id))
        XCTAssertEqual(planner.listeningDuration(of: episode), 600)

        player.addToQueue(id)

        try await waitUntil("the sections") { planner.remainingDuration(of: [id]) == 555 }
        XCTAssertEqual(planner.listeningDuration(of: episode), 555, "sped up at 2×")

        defaults.set(SectionAction.skip.rawValue, forKey: SectionPlaybackSettings.promotionsKey)
        try await waitUntil("the setting") { planner.remainingDuration(of: [id]) == 510 }
        let row = try XCTUnwrap(player.queue.first)
        XCTAssertEqual(
            QueueViewModel().queueSubtitle(for: row, libraryStore: library, planner: planner, plan: UpNextPlan()),
            "9 min"
        )

        // The podcast's own choice wins over the global one.
        let guid = try XCTUnwrap(library.storedPodcast(feedID: id.feedID)?.podcastGUID)
        PodcastSectionOverride.setOverrides([guid: PodcastSectionOverride(promotions: .play)], in: defaults)
        try await waitUntil("the override") { planner.remainingDuration(of: [id]) == 600 }
    }

    /// Sections timed on a file shorten nothing until the stream is known to be that file.
    @MainActor
    func testSavingsNeedTheAudioTheSectionsWereTimedOn() async throws {
        let (_, _, id, store, library) = try await makeEnvironment()
        let stored = try XCTUnwrap(library.episode(id: id))
        func timed(on size: Int64) -> StoredEpisode {
            StoredEpisode(
                id: id, title: stored.title, author: nil, enclosureURL: stored.enclosureURL, publicationDate: nil,
                duration: 600, artworkURL: nil, progress: 0, listening: stored.listening, controlRevision: 0,
                lastListenedAt: nil, download: nil, chaptersData: nil, segmentsURL: segmentsURL, fileTimelineSize: size
            )
        }
        let savings = SectionSavings(
            library: library, segmentStore: store,
            streamSizes: StreamSizes(probe: { StreamSize(bytes: 1_000, finalURL: $0) }), defaults: defaults
        )
        XCTAssertEqual(savings.timeSaved(in: timed(on: 1_000), from: 0), 0)

        savings.prepare([timed(on: 1_000)])

        try await waitUntil("the stream's length") { savings.timeSaved(in: timed(on: 1_000), from: 0) == 45 }
        XCTAssertEqual(savings.timeSaved(in: timed(on: 2_000), from: 0), 0)
    }

    @MainActor
    func testSegmentsAlreadyKnownGoWithTheItem() async throws {
        let (controller, engine, episode, _, _) = try await makeEnvironment()
        controller.playEpisode(episode)
        try await waitUntil("the sections") { !engine.sectionUpdates.isEmpty }

        controller.playEpisode(episode)

        XCTAssertEqual(engine.items.count, 2)
        XCTAssertEqual(engine.items[1].sections.map(\.range), [100..<160, 300..<330])
        XCTAssertEqual(engine.items[1].insertedAdAction, .skip)
        XCTAssertEqual(engine.items[1].speedUpRate, 2)
        XCTAssertEqual(engine.sectionUpdates.count, 1, "the second item needed no update")
    }

    @MainActor
    func testChangingSettingsWhilePlayingUpdatesTheEngine() async throws {
        let (controller, engine, episode, _, _) = try await makeEnvironment()
        controller.playEpisode(episode)
        try await waitUntil("the sections") { engine.sectionUpdates.count == 1 }

        defaults.set(SectionAction.skip.rawValue, forKey: SectionPlaybackSettings.promotionsKey)
        try await waitUntil("skip") { engine.sectionUpdates.count == 2 }
        XCTAssertEqual(engine.sectionUpdates[1].sections.map(\.action), [.skip, .skip])

        defaults.set(SectionAction.play.rawValue, forKey: SectionPlaybackSettings.insertedAdsKey)
        defaults.set(3.0, forKey: SectionPlaybackSettings.speedUpRateKey)
        try await waitUntil("the ads and rate") { engine.sectionUpdates.last?.insertedAds == .play }
        XCTAssertEqual(engine.sectionUpdates.last?.speedUpRate, 3)

        defaults.set(SectionAction.play.rawValue, forKey: SectionPlaybackSettings.promotionsKey)
        try await waitUntil("promotions left alone") { engine.sectionUpdates.last?.sections.isEmpty == true }
        XCTAssertEqual(engine.items.count, 1)
    }

    @MainActor
    func testEveryItemStartsWithTheCurrentSettings() async throws {
        defaults.set(SectionAction.skip.rawValue, forKey: SectionPlaybackSettings.promotionsKey)
        defaults.set(SectionAction.speedUp.rawValue, forKey: SectionPlaybackSettings.insertedAdsKey)
        defaults.set(1.5, forKey: SectionPlaybackSettings.speedUpRateKey)
        let (controller, engine, episode, store, library) = try await makeEnvironment()
        _ = await store.segments(for: try XCTUnwrap(library.episode(id: episode)))

        controller.playEpisode(episode)

        XCTAssertEqual(engine.items[0].sections.map(\.action), [.skip, .skip])
        XCTAssertEqual(engine.items[0].insertedAdAction, .speedUp)
        XCTAssertEqual(engine.items[0].speedUpRate, 1.5)
    }

    @MainActor
    func testAnEpisodeWithoutSegmentsStillGetsTheAdSettings() async throws {
        let (controller, engine, episode, _, _) = try await makeEnvironment(episodeSegments: nil)
        controller.playEpisode(episode)
        XCTAssertTrue(engine.items[0].sections.isEmpty)

        defaults.set(SectionAction.play.rawValue, forKey: SectionPlaybackSettings.insertedAdsKey)

        try await waitUntil("the ads action") { engine.sectionUpdates.last?.insertedAds == .play }
        XCTAssertEqual(engine.sectionUpdates.last?.sections, [])
        XCTAssertTrue(SegmentStubProtocol.requested.isEmpty)
    }

    @MainActor
    func testSettingsThatDoNotConcernSectionsDoNotTouchTheEngine() async throws {
        let (controller, engine, episode, _, _) = try await makeEnvironment()
        controller.playEpisode(episode)
        try await waitUntil("the sections") { engine.sectionUpdates.count == 1 }

        defaults.set(1.25, forKey: PlaybackPreferences.defaultRateKey)
        defaults.set(SectionAction.speedUp.rawValue, forKey: SectionPlaybackSettings.promotionsKey)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(engine.sectionUpdates.count, 1)
    }

    @MainActor
    func testThePlayingPodcastsOwnChoicesReachTheEngineAndFollowLiveChanges() async throws {
        let (controller, engine, episode, store, library) = try await makeEnvironment()
        _ = await store.segments(for: try XCTUnwrap(library.episode(id: episode)))
        let guid = try XCTUnwrap(library.storedPodcast(feedID: episode.feedID)?.podcastGUID)
        PodcastSectionOverride.setOverrides(
            [guid: PodcastSectionOverride(insertedAds: .play, promotions: .skip)], in: defaults
        )

        controller.playEpisode(episode)

        XCTAssertEqual(engine.items[0].insertedAdAction, .play)
        XCTAssertEqual(engine.items[0].sections.map(\.action), [.skip, .skip])
        XCTAssertEqual(engine.items[0].speedUpRate, 2)

        PodcastSectionOverride.setOverrides([guid: PodcastSectionOverride(promotions: .play)], in: defaults)
        try await waitUntil("override cleared for ads") { engine.sectionUpdates.last?.insertedAds == .skip }
        XCTAssertEqual(engine.sectionUpdates.last?.sections, [])
        XCTAssertEqual(engine.items.count, 1)
    }

    @MainActor
    func testANewSegmentsURLOnTheCurrentEpisodeUpdatesTheEngineWithoutRestartingPlayback() async throws {
        let (controller, engine, episode, _, library) = try await makeEnvironment(episodeSegments: nil)
        controller.playEpisode(episode)
        XCTAssertTrue(engine.sectionUpdates.isEmpty)
        let newURL = URL(string: "https://feeds.example.com/segments/e0.json?v=abcdef123456")!
        SegmentStubProtocol.respond(to: newURL, body: segmentsJSON)
        let feedURL = URL(string: "https://example.com/feed.xml")!

        _ = try await library.commitFeedRefresh(
            feedID: episode.feedID,
            outcome: .modified(Podcast(
                requestedURL: feedURL, effectiveURL: feedURL, title: "Show",
                episodes: [Episode(
                    guid: "e0", title: "Episode", enclosureURL: URL(string: "https://example.com/e0.mp3")!,
                    duration: 600, segmentsURL: newURL
                )]
            ), FeedResponseMetadata()),
            at: Date(), alertsAuthorized: false
        )

        try await waitUntil("the new sections") { engine.sectionUpdates.last?.sections.count == 2 }
        XCTAssertEqual(engine.items.count, 1, "the item isn't replaced")
        XCTAssertEqual(SegmentStubProtocol.requested, [newURL])
    }
}

final class PodcastSectionOverrideTests: XCTestCase {
    func testOverridesReplaceOnlyTheActionsTheyName() {
        let global = SectionPlaybackSettings(insertedAds: .skip, promotions: .speedUp, speedUpRate: 3)
        XCTAssertEqual(PodcastSectionOverride.effective(settings: global, override: nil), global)
        XCTAssertEqual(
            PodcastSectionOverride.effective(settings: global, override: PodcastSectionOverride(promotions: .play)),
            SectionPlaybackSettings(insertedAds: .skip, promotions: .play, speedUpRate: 3)
        )
        XCTAssertEqual(
            PodcastSectionOverride.effective(
                settings: global, override: PodcastSectionOverride(insertedAds: .speedUp, promotions: .skip)
            ),
            SectionPlaybackSettings(insertedAds: .speedUp, promotions: .skip, speedUpRate: 3)
        )
    }

    func testStorageRoundTripDropsEmptyEntriesAndGarbage() throws {
        let stored = ["a": PodcastSectionOverride(insertedAds: .play), "b": PodcastSectionOverride()]
        let data = PodcastSectionOverride.encode(stored)
        XCTAssertEqual(PodcastSectionOverride.decode(data), ["a": PodcastSectionOverride(insertedAds: .play)])
        XCTAssertEqual(PodcastSectionOverride.decode(Data("nope".utf8)), [:])
        XCTAssertEqual(PodcastSectionOverride.decode(nil), [:])
    }
}
