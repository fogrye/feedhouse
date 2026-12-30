import AVFoundation
import MediaPlayer
import UIKit
import XCTest
@testable import FeedHouse
import FeedHouseCore

/// The real AVPlayer engine and Now Playing bridge, which the rest of the suite replaces with manual stand-ins.
final class SmokeTests: XCTestCase {
    @MainActor
    func testAVPlayerStartsPlaybackWithoutExplicitSessionActivation() async throws {
        let url = try makeTemporaryDirectory().appendingPathComponent("tone.caf")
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

    /// A position still waiting for its audio must not outlive it, or the next episode is saved there.
    @MainActor
    func testAStoppedEngineHasNoPosition() throws {
        let episodeID = EpisodeID(feedID: FeedID(rawValue: "audio"), guid: "far")
        let engine = AVPlayerPlaybackEngine()
        engine.replaceCurrentItem(
            with: PlaybackEngineItem(episodeID: episodeID, mediaURL: URL(fileURLWithPath: "/nonexistent.mp3")),
            identity: PlaybackIdentity(episodeID: episodeID, itemGeneration: 1), position: 3_000, rate: 1,
            shouldPlay: false
        )
        XCTAssertEqual(engine.currentPosition(), 3_000)
        engine.stop()
        XCTAssertNil(engine.currentPosition())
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
}
