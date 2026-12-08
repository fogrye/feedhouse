import Foundation
import XCTest
@testable import FeedHouse

/// The Settings pickers write user defaults; these are the readers the app uses after a relaunch.
final class SettingsPreferencesTests: XCTestCase {
    func testSpeedAndTimeFormatChoicesReadBackFromTheirStoredKeys() throws {
        let defaults = try makeIsolatedDefaults()
        XCTAssertEqual(PlaybackPreferences.defaultRate(in: defaults), 1)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .hoursMinutesSeconds)

        defaults.set(1.5, forKey: PlaybackPreferences.defaultRateKey)
        defaults.set(DurationDisplayStyle.minutes.rawValue, forKey: DurationDisplayStyle.storageKey)

        XCTAssertEqual(PlaybackPreferences.defaultRate(in: defaults), 1.5)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .minutes)
    }

    func testPodcastStartRateFallsBackToTheDefaultSpeed() throws {
        let defaults = try makeIsolatedDefaults()
        defaults.set(1.25, forKey: PlaybackPreferences.defaultRateKey)
        XCTAssertEqual(PlaybackPreferences.startRate(forPodcast: "show", in: defaults), 1.25)
        XCTAssertEqual(PlaybackPreferences.startRate(forPodcast: nil, in: defaults), 1.25)

        PlaybackPreferences.setPodcastRates(["show": 1.5], in: defaults)

        XCTAssertEqual(PlaybackPreferences.startRate(forPodcast: "show", in: defaults), 1.5)
        XCTAssertEqual(PlaybackPreferences.startRate(forPodcast: "other", in: defaults), 1.25)
        XCTAssertTrue(PlaybackPreferences.learnsPodcastRates(in: defaults))
        defaults.set(false, forKey: PlaybackPreferences.learnsPodcastRatesKey)
        XCTAssertFalse(PlaybackPreferences.learnsPodcastRates(in: defaults))
    }

    func testPodcastRatesIgnoreGarbageAndInvalidSpeeds() {
        XCTAssertEqual(PlaybackPreferences.podcastRates(from: nil), [:])
        XCTAssertEqual(PlaybackPreferences.podcastRates(from: Data("nope".utf8)), [:])
        let stored = Data(#"{"good":1.5,"zero":0,"negative":-1}"#.utf8)
        XCTAssertEqual(PlaybackPreferences.podcastRates(from: stored), ["good": 1.5])
    }

    func testPickerChoicesAreLabelledForTheListener() {
        XCTAssertEqual(DurationDisplayStyle.hoursMinutesSeconds.label, "Hours (1:40:00)")
        XCTAssertEqual(DurationDisplayStyle.minutes.label, "Minutes (100:00)")
    }
}
