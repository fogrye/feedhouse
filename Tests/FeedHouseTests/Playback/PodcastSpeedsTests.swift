import Foundation
import XCTest
@testable import FeedHouse
import FeedHouseCore

@MainActor
final class PodcastSpeedsTests: XCTestCase {
    private struct Fixture {
        let store: LibraryStore
        let defaults: UserDefaults
        let proxy: PlayerProxy
        let speeds: PodcastSpeeds
        let guid: String
        let a: EpisodeID
        let b: EpisodeID
        let c: EpisodeID
    }

    private final class ActiveFlag {
        var isActive = true
    }

    private func makeFixture(flag: ActiveFlag = ActiveFlag()) async throws -> Fixture {
        let store = try await LibraryStore.open(inMemory: true)
        let episodes = try await store.followTestPodcast()
        let defaults = try makeIsolatedDefaults()
        let controller = PlaybackController(
            library: store, engine: ManualPlaybackEngine(),
            defaultRate: { [store] in
                PlaybackPreferences.startRate(forPodcast: store.podcast(feedID: $0.feedID)?.podcastGUID, in: defaults)
            }
        )
        let proxy = PlayerProxy(controller: controller, artworkStore: ArtworkStore())
        let speeds = PodcastSpeeds(
            library: store, player: proxy, defaults: defaults, sleep: { _ in }, isActive: { flag.isActive }
        )
        let guid = try XCTUnwrap(store.podcast(feedID: episodes.a.feedID)?.podcastGUID)
        return Fixture(
            store: store, defaults: defaults, proxy: proxy, speeds: speeds, guid: guid,
            a: episodes.a, b: episodes.b, c: episodes.c
        )
    }

    private func choose(_ rate: Double, in episode: EpisodeID, _ speeds: PodcastSpeeds) {
        speeds.rateChosen(rate, in: episode)
        speeds.settlePendingChoice()
    }

    func testThreeSettledChoicesBecomeThePodcastSpeedAndNewEpisodesStartAtIt() async throws {
        let f = try await makeFixture()

        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        XCTAssertNil(f.speeds.notice)
        choose(1.4, in: f.c, f.speeds)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.4])
        XCTAssertEqual(f.speeds.notice?.rate, 1.4)
        XCTAssertEqual(f.speeds.notice?.podcastTitle, "Test Podcast")
        f.proxy.playEpisode(f.a)
        XCTAssertEqual(f.proxy.playback.rate, 1.4)
    }

    func testUndoRestoresTheDefaultAndRestartsLearning() async throws {
        let f = try await makeFixture()
        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        choose(1.5, in: f.c, f.speeds)
        let notice = try XCTUnwrap(f.speeds.notice)

        f.speeds.undo(notice)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [:])
        XCTAssertNil(f.speeds.notice)
        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        XCTAssertNil(f.speeds.notice, "undo clears the history, so two choices aren't enough")
        choose(1.5, in: f.c, f.speeds)
        XCTAssertEqual(f.speeds.notice?.rate, 1.5)
    }

    func testUndoRestoresThePreviousPodcastSpeed() async throws {
        let f = try await makeFixture()
        f.speeds.setRate(1.25, forPodcast: f.guid)
        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        choose(1.5, in: f.c, f.speeds)
        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.5])

        f.speeds.undo(try XCTUnwrap(f.speeds.notice))

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.25])
    }

    func testPickingTheStartSpeedAgainDiscardsEarlierChoices() async throws {
        let f = try await makeFixture()

        choose(1.5, in: f.a, f.speeds)
        choose(1.0, in: f.b, f.speeds)
        choose(1.5, in: f.c, f.speeds)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [:])
        XCTAssertNil(f.speeds.notice)
    }

    func testAChangeCountsOnlyOnceItSettlesSoCorrectionsDoNot() async throws {
        let f = try await makeFixture()
        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)

        f.speeds.rateChosen(1.4, in: f.c)
        f.speeds.rateChosen(1.5, in: f.c)
        await f.speeds.settleTask?.value

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.5])
    }

    func testAChangeInAnotherEpisodeSettlesThePendingOneImmediately() async throws {
        let f = try await makeFixture()

        f.speeds.rateChosen(1.5, in: f.a)
        f.speeds.rateChosen(1.5, in: f.b)
        f.speeds.settlePendingChoice()
        f.speeds.rateChosen(1.5, in: f.c)
        f.speeds.settlePendingChoice()

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.5])
    }

    func testEditingSwitchesThePlayingEpisodeOnlyWhileItIsAtTheOldStartSpeed() async throws {
        let f = try await makeFixture()
        f.proxy.playEpisode(f.a)

        f.speeds.setRate(1.5, forPodcast: f.guid)
        XCTAssertEqual(f.proxy.playback.rate, 1.5)

        f.proxy.setRate(2)
        f.speeds.setRate(1.25, forPodcast: f.guid)
        XCTAssertEqual(f.proxy.playback.rate, 2, "a speed the listener chose for this episode stays")
        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.25])

        f.speeds.setRate(1.0, forPodcast: f.guid)
        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [:], "the default speed clears the entry")
    }

    func testEditingClearsLearningHistory() async throws {
        let f = try await makeFixture()
        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)

        f.speeds.setRate(2, forPodcast: f.guid)
        choose(2.5, in: f.c, f.speeds)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 2])
        XCTAssertNil(f.speeds.notice)
    }

    func testNothingIsLearnedWhileLearningIsOff() async throws {
        let f = try await makeFixture()
        f.defaults.set(false, forKey: PlaybackPreferences.learnsPodcastRatesKey)

        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        choose(1.5, in: f.c, f.speeds)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [:])
        XCTAssertNil(f.speeds.notice)
    }

    func testASpeedLearnedInTheBackgroundIsAnnouncedWhenTheAppBecomesActive() async throws {
        let flag = ActiveFlag()
        flag.isActive = false
        let f = try await makeFixture(flag: flag)

        choose(1.5, in: f.a, f.speeds)
        choose(1.5, in: f.b, f.speeds)
        choose(1.5, in: f.c, f.speeds)

        XCTAssertEqual(PlaybackPreferences.podcastRates(in: f.defaults), [f.guid: 1.5])
        XCTAssertNil(f.speeds.notice)
        f.speeds.sceneBecameActive()
        XCTAssertEqual(f.speeds.notice?.rate, 1.5)
    }
}
