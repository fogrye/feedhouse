import Foundation
import PodKnotCore
import UIKit

struct PlaybackIdentity: Hashable, Sendable {
    let episodeID: EpisodeID
    let itemGeneration: UInt64
}

struct PreparedSnapshot {
    let identity: PlaybackIdentity
    let title: String
    let podcastTitle: String
    let description: String?
    let author: String?
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let chapters: [Chapter]
    let artwork: UIImage?
    let palette: ArtworkPalette
    let revision: UInt64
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
        var next = duration.flatMap { $0.isFinite && $0 > position ? $0 : nil }
        for chapter in chapters {
            let start = chapter.startTime
            guard start.isFinite, start > position else { continue }
            if let duration, start > duration { continue }
            if let next, start >= next { continue }
            next = start
        }
        return next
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

struct PlayerPreparedInput: Hashable {
    let identity: PlaybackIdentity
    let title: String
    let podcastTitle: String
    let description: String?
    let author: String?
    let publicationDate: Date?
    let duration: TimeInterval?
    let artworkURL: URL?
    let chapters: [Chapter]
}

struct PlayerControllerProjection {
    let prepared: PlayerPreparedInput?
    let playback: PlaybackProjection
    var clock: ClockProjection
    let queue: [QueueRowProjection]
    let sleepTimer: SleepTimerProjection
    let actionError: PlayerActionError?
}
