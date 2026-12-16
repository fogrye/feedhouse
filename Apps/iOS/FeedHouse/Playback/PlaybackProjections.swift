import Foundation
import FeedHouseCore
import UIKit

struct PlaybackIdentity: Hashable, Sendable {
    let episodeID: EpisodeID
    let itemGeneration: UInt64
}

/// The prepared input with its artwork; `prepared.title` and the other input fields read through to `input`.
@dynamicMemberLookup
struct PreparedSnapshot {
    let input: PlayerPreparedInput
    let artwork: UIImage?
    let palette: ArtworkPalette
    let revision: UInt64

    subscript<Value>(dynamicMember keyPath: KeyPath<PlayerPreparedInput, Value>) -> Value {
        input[keyPath: keyPath]
    }
}

enum TransportState: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case buffering
    case failed
}

enum PlaybackFailure: Error, Equatable, Sendable {
    case unavailable
    case engine(String)
}

struct PlaybackProjection: Equatable, Sendable {
    let identity: PlaybackIdentity?
    let state: TransportState
    let duration: TimeInterval?
    let rate: Double
    let failure: PlaybackFailure?
    /// Playback waits on a seek the engine has not landed yet; AVPlayer keeps playing the old audio until it does.
    var isSeeking = false

    static let idle = PlaybackProjection(identity: nil, state: .idle, duration: nil, rate: 1, failure: nil)

    /// Opening a stream, refilling its buffer and fetching a seek target all wait on the network,
    /// so all of them pulse the progress bar.
    var isWaiting: Bool {
        state == .loading || state == .buffering || isSeeking
    }
}

struct ClockProjection: Equatable, Sendable {
    let identity: PlaybackIdentity?
    let position: TimeInterval
    let revision: UInt64

    static let empty = ClockProjection(identity: nil, position: 0, revision: 0)
}

struct QueueRowProjection: Equatable, Sendable {
    let episodeID: EpisodeID
    let title: String
    let podcastTitle: String
    let artworkURL: URL?
}

enum SleepTimerProjection: Equatable, Sendable {
    case inactive
    case duration(deadline: Date, remaining: TimeInterval, total: TimeInterval)
    case endOfChapter(PlaybackIdentity, end: TimeInterval, total: TimeInterval)
    case endOfEpisode(PlaybackIdentity, total: TimeInterval?)
}

enum SleepChapterBoundary {
    static func next(in chapters: [Chapter], after position: TimeInterval, duration: TimeInterval?) -> TimeInterval? {
        guard !chapters.isEmpty else { return nil }
        let end = duration.flatMap { $0.isFinite && $0 > position ? $0 : nil }
        let starts = chapters.map(\.startTime).filter { $0.isFinite && $0 > position && !($0 > (duration ?? .infinity)) }
        return (starts + [end].compactMap { $0 }).min()
    }
}

enum PlayerActionError: Error, Equatable, Sendable {
    case noCurrentEpisode
    case unknownEpisode(EpisodeID)
    case durationUnavailable
    case invalidSeek
    case invalidRate
    case invalidSleepDuration
    case retryUnavailable
    case seekFailed
    case persistenceFailed
}

/// A promotion section of the current episode with what playback does there.
struct AdMark: Equatable, Hashable, Sendable {
    let range: Range<TimeInterval>
    let kind: ListeningSegmentKind
    let action: SectionAction

    /// Only host-read ads and self-promotions; intros and outros aren't drawn.
    static func make(_ segments: [ListeningSegment], action: SectionAction) -> [AdMark] {
        segments.compactMap { segment in
            guard segment.kind == .hostReadAd || segment.kind == .selfPromotion else { return nil }
            return AdMark(range: segment.start ..< segment.end, kind: segment.kind, action: action)
        }
        .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}

struct PlayerPreparedInput: Hashable {
    let identity: PlaybackIdentity
    let title: String
    let podcastTitle: String
    let author: String?
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let chapters: [Chapter]
    /// Host-read ads and self-promotions in the ad-free timeline; empty when the episode has none.
    var adMarks: [AdMark] = []
}

struct PlayerControllerProjection {
    let prepared: PlayerPreparedInput?
    let playback: PlaybackProjection
    var clock: ClockProjection
    let queue: [QueueRowProjection]
    let sleepTimer: SleepTimerProjection
    let actionError: PlayerActionError?
}
