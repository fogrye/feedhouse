import Foundation
import Observation
import PodKnotCore

@MainActor @Observable
final class DownloadsViewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case unplayed = "Unplayed"

        var id: Self { self }
    }

    var filter: Filter = .all
    var pendingRemovals: Set<EpisodeID> = []

    func items(in downloads: DownloadService) -> [DownloadSnapshot] {
        downloads.items.values.sorted {
            if $0.episodeID.feedID.rawValue == $1.episodeID.feedID.rawValue {
                return $0.episodeID.guid < $1.episodeID.guid
            }
            return $0.episodeID.feedID.rawValue < $1.episodeID.feedID.rawValue
        }
    }

    func filteredItems(_ items: [DownloadSnapshot], libraryStore: LibraryStore) -> [DownloadSnapshot] {
        guard filter == .unplayed else { return items }
        return items.filter { item in
            guard let episode = libraryStore.episode(id: item.episodeID) else { return true }
            return !episode.isPlayed
        }
    }

    func storageProgress(for downloads: DownloadService) -> Double {
        let downloaded = downloads.storageSummary.downloadedBytes
        let total = downloaded + downloads.storageSummary.freeBytes
        guard total > 0 else { return 0 }
        return Double(downloaded) / Double(total)
    }

    func episodeRowState(for item: DownloadSnapshot) -> EpisodeRowState {
        switch item.state {
        case .queued:
            .downloading(progress: 0)
        case let .downloading(progress):
            .downloading(progress: normalized(progress))
        case .downloaded:
            item.localURL == nil ? .failed : .downloaded
        case .failed(.storageFull):
            .storageBlocked
        case .failed, .cancelled:
            .failed
        }
    }

    func downloadSubtitle(for item: DownloadSnapshot) -> String {
        switch item.state {
        case .queued:
            return "Waiting to download"
        case let .downloading(progress):
            let percentage = normalized(progress)
                .formatted(.percent.precision(.fractionLength(0)))
            let expected = item.bytesExpected > 0 ? bytes(item.bytesExpected) : "unknown size"
            return "Downloading \(percentage) · \(bytes(item.bytesWritten)) of \(expected)"
        case .downloaded:
            return item.localURL == nil ? "Offline" : "Available offline"
        case let .failed(failure):
            return failureMessage(failure)
        case .cancelled:
            return "Download cancelled"
        }
    }

    func removeDownload(_ episodeID: EpisodeID, downloads: DownloadService) {
        guard pendingRemovals.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingRemovals.remove(episodeID) }
            await downloads.remove(episodeID)
        }
    }

    func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }

    private func normalized(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    private func failureMessage(_ failure: DownloadFailure) -> String {
        switch failure {
        case let .transport(message: message):
            message.isEmpty ? "Download failed" : message
        case let .httpStatus(code):
            "Download failed (HTTP \(code))"
        case .storageFull:
            "Storage full"
        case .missingFile:
            "Saved audio unavailable"
        case .invalidTaskIdentity:
            "Download needs to restart"
        case .persistence:
            "Couldn’t save download"
        }
    }

    func rowIdentifier(for episodeID: EpisodeID) -> String {
        "download.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }
}
