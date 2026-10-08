import Foundation
import FeedHouseCore

enum DownloadFailure: Equatable, Sendable {
    case transport(message: String)
    case httpStatus(code: Int)
    case storageFull
    case missingFile
    case invalidTaskIdentity
    case persistence
}

enum DownloadItemState: Equatable, Sendable {
    case queued
    case downloading(progress: Double)
    case downloaded(relativePath: String)
    case failed(DownloadFailure)
    case cancelled
}

struct DownloadSnapshot: Equatable, Sendable {
    let episodeID: EpisodeID
    let state: DownloadItemState
    let bytesWritten: Int64
    let bytesExpected: Int64
    let localURL: URL?
}

struct StorageSummary: Equatable, Sendable {
    let downloadedBytes: Int64
    let freeBytes: Int64
}

#if DEBUG
enum DownloadFixtureState {
    case downloading(bytesWritten: Int64, bytesExpected: Int64)
    case failed(DownloadFailure)
    case downloaded(Data)
    case cancelled
}
#endif
