import AVFoundation
import MediaPlayer
import UIKit
import XCTest
@testable import PodKnot
import PodKnotCore

final class SmokeTests: XCTestCase {
    func testAppAndCoreLink() {
        _ = FeedID(rawValue: "smoke")
    }

    @MainActor
    func testAVPlayerStartsPlaybackWithoutExplicitSessionActivation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        buffer.floatChannelData?[0].initialize(repeating: 0, count: 16_000)
        let audioFile = try AVAudioFile(forWriting: url, settings: format.settings)
        try audioFile.write(from: buffer)

        let episodeID = EpisodeID(feedID: FeedID(rawValue: "audio"), guid: "tone")
        let identity = PlaybackIdentity(episodeID: episodeID, itemGeneration: 1)
        let engine = AVPlayerPlaybackEngine()
        defer { engine.stop() }
        let progressing = expectation(description: "AVPlayer advances a local audio file")
        var didAdvance = false
        engine.eventHandler = { event in
            if case .time(_, let position) = event, position > 0, !didAdvance {
                didAdvance = true
                progressing.fulfill()
            }
        }
        engine.replaceCurrentItem(
            with: PlaybackEngineItem(episodeID: episodeID, mediaURL: url),
            identity: identity,
            position: 0,
            rate: 1,
            shouldPlay: true
        )
        await fulfillment(of: [progressing], timeout: 5)
    }

    @MainActor
    func testNowPlayingInfoIncludesArtwork() throws {
        let identity = PlaybackIdentity(
            episodeID: EpisodeID(feedID: FeedID(rawValue: "feed"), guid: "episode"),
            itemGeneration: 1
        )
        let image = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: CGSize(width: 10, height: 10)))
        }
        let artwork = SystemAudioBridge.mediaArtwork(for: image)
        let projection = PlayerControllerProjection(
            prepared: PlayerPreparedInput(
                identity: identity,
                title: "Episode",
                podcastTitle: "Podcast",
                description: nil,
                author: "Host",
                publicationDate: nil,
                duration: 60,
                artworkURL: nil,
                chapters: []
            ),
            playback: PlaybackProjection(
                identity: identity,
                state: .playing,
                duration: 60,
                rate: 1,
                failure: nil
            ),
            clock: ClockProjection(identity: identity, position: 12, revision: 0),
            queue: [],
            sleepTimer: .inactive,
            actionError: nil
        )

        let info = try XCTUnwrap(SystemAudioBridge.nowPlayingInfo(for: projection, artwork: artwork))

        XCTAssertNotNil(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Host")
        let rendered = DispatchQueue.global().sync {
            artwork.image(at: CGSize(width: 5, height: 5))
        }
        XCTAssertNotNil(rendered)
    }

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
        XCTAssertEqual(denseChapters.count, 6)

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

    func testDurationDisplayStyleDefaultsToHoursAndPersistsUserChoice() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: DurationDisplayStyle.storageKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: DurationDisplayStyle.storageKey)
            } else {
                defaults.removeObject(forKey: DurationDisplayStyle.storageKey)
            }
        }

        defaults.removeObject(forKey: DurationDisplayStyle.storageKey)
        XCTAssertEqual(DurationDisplayStyle.current, .hoursMinutesSeconds)
        XCTAssertEqual(PlaybackProgressFormat.time(5_999), "99:59")
        XCTAssertEqual(PlaybackProgressFormat.time(6_000), "1:40:00")

        defaults.set(
            DurationDisplayStyle.minutes.rawValue,
            forKey: DurationDisplayStyle.storageKey
        )
        XCTAssertEqual(DurationDisplayStyle.current, .minutes)
        XCTAssertEqual(PlaybackProgressFormat.time(3_600), "60:00")

        defaults.set(
            DurationDisplayStyle.hoursMinutesSeconds.rawValue,
            forKey: DurationDisplayStyle.storageKey
        )
        XCTAssertEqual(DurationDisplayStyle.current, .hoursMinutesSeconds)
        XCTAssertEqual(PlaybackProgressFormat.time(3_599), "59:59")
        XCTAssertEqual(PlaybackProgressFormat.time(3_600), "1:00:00")
        XCTAssertEqual(PlaybackProgressFormat.time(6_000), "1:40:00")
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
}
