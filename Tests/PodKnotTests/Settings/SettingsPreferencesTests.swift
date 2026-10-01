import Foundation
import XCTest
@testable import PodKnot

/// The Settings pickers write user defaults; these are the readers the app uses after a relaunch.
final class SettingsPreferencesTests: XCTestCase {
    func testThemeSpeedAndTimeFormatChoicesReadBackFromTheirStoredKeys() throws {
        let defaults = try makeIsolatedDefaults()
        XCTAssertEqual(PlaybackPreferences.defaultRate(in: defaults), 1)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .hoursMinutesSeconds)
        XCTAssertNil(defaults.string(forKey: AppTheme.storageKey).flatMap(AppTheme.init(rawValue:)))

        defaults.set(1.5, forKey: PlaybackPreferences.defaultRateKey)
        defaults.set(DurationDisplayStyle.minutes.rawValue, forKey: DurationDisplayStyle.storageKey)
        defaults.set(AppTheme.ember.rawValue, forKey: AppTheme.storageKey)

        XCTAssertEqual(PlaybackPreferences.defaultRate(in: defaults), 1.5)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .minutes)
        XCTAssertEqual(defaults.string(forKey: AppTheme.storageKey).flatMap(AppTheme.init(rawValue:)), .ember)
    }

    func testPickerChoicesAreLabelledForTheListener() {
        XCTAssertEqual(DurationDisplayStyle.hoursMinutesSeconds.label, "Hours (1:40:00)")
        XCTAssertEqual(DurationDisplayStyle.minutes.label, "Minutes (100:00)")
        XCTAssertEqual(Set(AppTheme.allCases.map(\.name)), ["Petrol", "Ember", "Leaf"])
        XCTAssertEqual(AppTheme.petrol.mood, "Calm and premium")
        XCTAssertEqual(AppTheme.ember.mood, "Editorial and energetic")
        XCTAssertEqual(AppTheme.leaf.mood, "Fresh and optimistic")
    }
}
