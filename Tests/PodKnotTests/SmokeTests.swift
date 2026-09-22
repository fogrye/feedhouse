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

    func testDurationDisplayStylePersistsAndChangesOnlyLongDurations() {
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
        XCTAssertEqual(PlaybackProgressFormat.time(5_999), "99:59")
        XCTAssertEqual(PlaybackProgressFormat.time(6_000), "100:00")

        defaults.set(
            DurationDisplayStyle.hoursMinutesSeconds.rawValue,
            forKey: DurationDisplayStyle.storageKey
        )
        XCTAssertEqual(DurationDisplayStyle.current, .hoursMinutesSeconds)
        XCTAssertEqual(PlaybackProgressFormat.time(3_599), "59:59")
        XCTAssertEqual(PlaybackProgressFormat.time(3_600), "1:00:00")
        XCTAssertEqual(PlaybackProgressFormat.time(6_000), "1:40:00")
    }
}
