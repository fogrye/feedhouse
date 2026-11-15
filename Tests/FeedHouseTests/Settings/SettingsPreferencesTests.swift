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

    func testPickerChoicesAreLabelledForTheListener() {
        XCTAssertEqual(DurationDisplayStyle.hoursMinutesSeconds.label, "Hours (1:40:00)")
        XCTAssertEqual(DurationDisplayStyle.minutes.label, "Minutes (100:00)")
    }
}
