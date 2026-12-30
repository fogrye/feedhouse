import UIKit
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// How playback and episode rows present time: chapter marks on the seek bar, durations and relative dates.
final class PlaybackPresentationTests: XCTestCase {
    func testSeekbarConsolidatesOnlyShortVisualChapterIntervals() {
        let denseChapters = [
            Chapter(title: "Start", startTime: 0),
            Chapter(title: "One second", startTime: 1),
            Chapter(title: "One twenty", startTime: 80),
            Chapter(title: "Two minutes", startTime: 120),
            Chapter(title: "Five minutes", startTime: 300),
            Chapter(title: "Tiny ending", startTime: 3_590)
        ]

        XCTAssertEqual(
            ChapterSeekBarView.visualChapterStarts(chapters: denseChapters, duration: 3_600),
            [0, 120, 300]
        )

        let usableChapters = [
            Chapter(title: "Start", startTime: 0),
            Chapter(title: "Three minutes", startTime: 180),
            Chapter(title: "Five minutes", startTime: 300)
        ]
        XCTAssertEqual(
            ChapterSeekBarView.visualChapterStarts(chapters: usableChapters, duration: 3_600),
            [0, 180, 300]
        )
    }

    @MainActor
    func testChapterSeekbarSnapsToChapterStartFromEitherSideOfGap() {
        let bar = ChapterSeekBarView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.configure(
            duration: 1_800,
            position: 0,
            chapters: [
                Chapter(title: "First", startTime: 0),
                Chapter(title: "Second", startTime: 600),
                Chapter(title: "Third", startTime: 1_200)
            ],
            showsChapterHeading: true,
            isEnabled: true,
            accent: .systemTeal
        )

        // A four-point capture range still bridges the visual gap without swallowing nearby seeks.
        XCTAssertLessThan(bar.position(forTrackX: 106), 600)
        XCTAssertEqual(bar.position(forTrackX: 107), 600)
        XCTAssertEqual(bar.position(forTrackX: 115), 600)
        XCTAssertGreaterThan(bar.position(forTrackX: 116), 600)
        XCTAssertLessThan(bar.position(forTrackX: 206), 1_200)
        XCTAssertEqual(bar.position(forTrackX: 207), 1_200)
    }

    func testScrubStageSlowsWithVerticalDistanceBelowTrack() {
        let expected: [(distance: CGFloat, multiplier: Double)] = [
            (-40, 1), (0, 1), (49, 1), (50, 0.5), (99, 0.5),
            (100, 0.25), (149, 0.25), (150, 0.1), (400, 0.1)
        ]
        for (distance, multiplier) in expected {
            XCTAssertEqual(
                Double(ChapterSeekBarView.scrubStage(forDistanceBelowTrack: distance).multiplier),
                multiplier,
                "distance \(distance)"
            )
        }
    }

    func testDurationDisplayStyleDefaultsToHoursAndFollowsTheStoredChoice() throws {
        let defaults = try makeIsolatedDefaults()
        let key = DurationDisplayStyle.storageKey
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .hoursMinutesSeconds)
        defaults.set(DurationDisplayStyle.minutes.rawValue, forKey: key)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .minutes)
        defaults.set(DurationDisplayStyle.hoursMinutesSeconds.rawValue, forKey: key)
        XCTAssertEqual(DurationDisplayStyle.stored(in: defaults), .hoursMinutesSeconds)

        XCTAssertEqual(PlaybackProgressFormat.time(5_999, style: .hoursMinutesSeconds), "1:39:59")
        XCTAssertEqual(PlaybackProgressFormat.time(3_599, style: .hoursMinutesSeconds), "59:59")
        XCTAssertEqual(PlaybackProgressFormat.time(3_600, style: .hoursMinutesSeconds), "1:00:00")
        XCTAssertEqual(PlaybackProgressFormat.time(6_000, style: .hoursMinutesSeconds), "1:40:00")
        XCTAssertEqual(PlaybackProgressFormat.time(3_600, style: .minutes), "60:00")
    }

    /// Chapter and segment times come from feeds and servers.
    func testTimesNoIntegerHoldsAreShownWithoutCrashing() {
        for time in [1e300, .infinity, .nan] { XCTAssertEqual(PlaybackProgressFormat.time(time, style: .minutes), "—") }
        XCTAssertEqual(PlaybackProgressFormat.time(-1e300, style: .minutes), "0:00")
        XCTAssertEqual(ChapterAdLabel.text(seconds: 1e300, action: .play), "Ad 43200:00")
    }

    @MainActor
    func testEpisodeRowRelativeDatesUseCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 9, day: 24, hour: 0, minute: 5
        )))
        let sameDay = try XCTUnwrap(calendar.date(byAdding: .minute, value: 1, to: now))
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .minute, value: -10, to: now))
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -2, to: now))

        XCTAssertEqual(EpisodeRowPresentation.relativeDate(sameDay, now: now, calendar: calendar), "Today")
        XCTAssertEqual(EpisodeRowPresentation.relativeDate(yesterday, now: now, calendar: calendar), "Yesterday")
        let olderLabel = EpisodeRowPresentation.relativeDate(earlier, now: now, calendar: calendar)
        XCTAssertFalse(["Today", "Yesterday"].contains(olderLabel))
    }

    func testLongOutputNamesAreCutToWholeWords() {
        let expected = [
            "AirPods Pro": "AirPods Pro",
            "Yurii's AirPods Pro": "AirPods Pro",
            "Yurii’s AirPods Pro (2nd generation)": "AirPods Pro",
            "Yurii – AirPods Pro": "AirPods Pro",
            "Yurii’s AirPods Pro - Find My": "AirPods Pro",
            "Living Room HomePod mini": "Living Room",
            "Kitchen & Dining Room": "Kitchen",
            "Bose QuietComfort Ultra Headphones": "Bose",
            "Навушники Юрія Кувшинова": "Навушники Юрія",
            "SoundcoreLibertyAir2Pro": "Bluetooth",
            "": "Bluetooth",
        ]
        for (name, title) in expected {
            XCTAssertEqual(AudioOutput.shortTitle(name, kind: "Bluetooth"), title, name)
        }
    }
}
