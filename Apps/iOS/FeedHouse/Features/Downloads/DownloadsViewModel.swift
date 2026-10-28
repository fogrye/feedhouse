import Foundation
import Observation
import FeedHouseCore

@MainActor @Observable
final class DownloadsViewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case unplayed = "Unplayed"

        var id: Self { self }
    }

    /// Removed downloads stay on disk while the undo toast is up; the rows are hidden meanwhile.
    struct PendingRemoval: Equatable {
        let episodeIDs: Set<EpisodeID>
        let generation: Int
    }

    static let undoDuration: Duration = .seconds(4)

    var filter: Filter = .all
    var isSelecting = false
    var selection: Set<EpisodeID> = []
    var confirmingRemoval = false
    var episodeInfo: EpisodeID?
    private(set) var pendingRemoval: PendingRemoval?
    @ObservationIgnored private var removalGeneration = 0
    @ObservationIgnored private var removalTask: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    // MARK: Projection

    /// Newest episodes first, without those awaiting removal.
    func items(in downloads: DownloadService, libraryStore: LibraryStore) -> [DownloadSnapshot] {
        let hidden = pendingRemoval?.episodeIDs ?? []
        return downloads.items.values
            .filter { !hidden.contains($0.episodeID) }
            .sorted { lhs, rhs in
                let lhsDate = libraryStore.episode(id: lhs.episodeID)?.publicationDate ?? .distantPast
                let rhsDate = libraryStore.episode(id: rhs.episodeID)?.publicationDate ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                if lhs.episodeID.feedID.rawValue != rhs.episodeID.feedID.rawValue {
                    return lhs.episodeID.feedID.rawValue < rhs.episodeID.feedID.rawValue
                }
                return lhs.episodeID.guid < rhs.episodeID.guid
            }
    }

    func filteredItems(_ items: [DownloadSnapshot], libraryStore: LibraryStore) -> [DownloadSnapshot] {
        guard filter == .unplayed else { return items }
        return items.filter { item in
            guard let episode = libraryStore.episode(id: item.episodeID) else { return true }
            return !episode.isPlayed
        }
    }

    /// Downloaded bytes, less the downloads awaiting removal so the card matches the visible rows.
    func downloadedBytes(in downloads: DownloadService) -> Int64 {
        let hidden = pendingRemoval?.episodeIDs ?? []
        let hiddenBytes = hidden.reduce(into: Int64(0)) { total, episodeID in
            if let item = downloads.items[episodeID], case .downloaded = item.state, item.localURL != nil {
                total += max(0, item.bytesWritten)
            }
        }
        return max(0, downloads.storageSummary.downloadedBytes - hiddenBytes)
    }

    func storageProgress(for downloads: DownloadService) -> Double {
        let downloaded = downloadedBytes(in: downloads)
        let total = downloaded + downloads.storageSummary.freeBytes
        guard total > 0 else { return 0 }
        return Double(downloaded) / Double(total)
    }

    func isStorageFull(_ items: [DownloadSnapshot]) -> Bool {
        items.contains { $0.state == .failed(.storageFull) }
    }

    func summaryTitle(for items: [DownloadSnapshot], downloads: DownloadService) -> String {
        guard !items.isEmpty else { return "No downloads" }
        return "\(items.count) \(items.count == 1 ? "episode" : "episodes") · \(bytes(downloadedBytes(in: downloads)))"
    }

    func availabilityText(for items: [DownloadSnapshot], downloads: DownloadService) -> String {
        let available = "\(bytes(downloads.storageSummary.freeBytes)) available"
        return isStorageFull(items) ? "iPhone storage full · \(available)" : available
    }

    func episodeRowState(for item: DownloadSnapshot) -> EpisodeRowState {
        switch item.state {
        // Waiting transfers read "Queued" with no progress track, as in the design.
        case .queued:
            .queued
        case let .downloading(progress):
            isWaiting(item) ? .queued : .downloading(progress: normalized(progress))
        case .downloaded:
            item.localURL == nil ? .failed : .downloaded
        case .failed(.storageFull):
            .storageBlocked
        case .failed:
            .failed
        // A stop the listener asked for is not a problem: no warning glyph, Retry stays on the row.
        case .cancelled:
            .available
        }
    }

    func downloadSubtitle(for item: DownloadSnapshot, podcastTitle: String?) -> String {
        let size = sizeText(for: item)
        switch item.state {
        case .queued:
            return joined("Queued", size)
        case let .downloading(progress):
            guard !isWaiting(item) else { return joined("Queued", size) }
            let percentage = normalized(progress).formatted(.percent.precision(.fractionLength(0)))
            let transferred = item.bytesExpected > 0
                ? Self.transferText(written: item.bytesWritten, expected: item.bytesExpected)
                : bytes(item.bytesWritten)
            return "Downloading \(percentage) · \(transferred)"
        case .downloaded:
            return item.localURL == nil
                ? joined("File missing", podcastTitle)
                : joined(podcastTitle, size)
        case .failed(.storageFull):
            return joined("Waiting for space", size)
        case .failed(.missingFile):
            return joined("File missing", podcastTitle)
        case .failed:
            return joined("Download failed", size)
        case .cancelled:
            return joined("Cancelled", podcastTitle, size)
        }
    }

    /// The failure reason VoiceOver reads after the subtitle.
    func failureDetail(for item: DownloadSnapshot) -> String? {
        guard case let .failed(failure) = item.state else { return nil }
        switch failure {
        case let .transport(message: message): return message.isEmpty ? nil : message
        case let .httpStatus(code): return "HTTP \(code)"
        case .storageFull, .missingFile: return nil
        case .invalidTaskIdentity: return "Download needs to restart"
        case .persistence: return "Couldn’t save download"
        }
    }

    func isActive(_ item: DownloadSnapshot) -> Bool {
        switch item.state {
        case .queued, .downloading: true
        default: false
        }
    }

    /// The progress of a transfer that is moving bytes, for the ring with Stop. A waiting one keeps the menu.
    func transferProgress(_ item: DownloadSnapshot) -> Double? {
        guard case let .downloading(progress) = item.state, !isWaiting(item) else { return nil }
        return normalized(progress)
    }

    func canRetry(_ item: DownloadSnapshot) -> Bool {
        switch item.state {
        case .failed, .cancelled: true
        default: false
        }
    }

    /// Retry takes the trailing slot for a failed or stopped transfer. Waiting for space keeps the menu: the
    /// fix is freeing storage, not retrying one episode.
    func showsRetryButton(_ item: DownloadSnapshot) -> Bool {
        canRetry(item) && item.state != .failed(.storageFull)
    }

    func rowIdentifier(for episodeID: EpisodeID) -> String {
        "download.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }

    // MARK: Selection

    func beginSelecting() {
        selection = []
        isSelecting = true
    }

    func endSelecting() {
        isSelecting = false
        selection = []
        confirmingRemoval = false
    }

    func toggleSelection(_ episodeID: EpisodeID) {
        if selection.remove(episodeID) == nil { selection.insert(episodeID) }
    }

    var selectionTitle: String {
        selection.isEmpty ? "Select Downloads" : "\(selection.count) Selected"
    }

    var removeSelectionTitle: String {
        "Remove \(selection.count) \(selection.count == 1 ? "Download" : "Downloads")"
    }

    func removeSelection(downloads: DownloadService) {
        let episodeIDs = selection
        endSelecting()
        remove(episodeIDs, downloads: downloads)
    }

    // MARK: Removal with undo

    var removalMessage: String? {
        guard let count = pendingRemoval?.episodeIDs.count else { return nil }
        return "Removed \(count) \(count == 1 ? "download" : "downloads")"
    }

    func remove(_ episodeIDs: Set<EpisodeID>, downloads: DownloadService) {
        guard !episodeIDs.isEmpty else { return }
        // A second removal settles the first; one toast undoes one batch.
        commitPendingRemoval(downloads: downloads)
        removalGeneration += 1
        let generation = removalGeneration
        pendingRemoval = PendingRemoval(episodeIDs: episodeIDs, generation: generation)
        let sleep = self.sleep
        removalTask = Task { @MainActor [weak self] in
            do { try await sleep(Self.undoDuration) } catch { return }
            guard let self, pendingRemoval?.generation == generation else { return }
            commitPendingRemoval(downloads: downloads)
        }
    }

    func undoRemoval() {
        removalTask?.cancel()
        removalTask = nil
        pendingRemoval = nil
    }

    /// Removes the hidden downloads now: when the toast times out, a new removal starts, or the screen closes.
    func commitPendingRemoval(downloads: DownloadService) {
        removalTask?.cancel()
        removalTask = nil
        guard let pending = pendingRemoval else { return }
        pendingRemoval = nil
        Task { @MainActor in
            for episodeID in pending.episodeIDs {
                await downloads.remove(episodeID)
            }
            downloads.resumeStorageBlocked(minimumFreedBytes: DownloadAutomationPolicy.resumeFreedBytes)
        }
    }

    // MARK: Formatting

    func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }

    /// "24 of 52 MB", keeping the unit on the first figure only when the two differ.
    nonisolated static func transferText(written: Int64, expected: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let total = formatter.string(fromByteCount: max(0, expected))
        let done = formatter.string(fromByteCount: max(0, written))
        let totalUnit = total.split(separator: " ").last
        let doneParts = done.split(separator: " ")
        if doneParts.count == 2, doneParts.last == totalUnit {
            return "\(doneParts[0]) of \(total)"
        }
        return "\(done) of \(total)"
    }

    private func sizeText(for item: DownloadSnapshot) -> String? {
        let size = item.bytesExpected > 0 ? item.bytesExpected : item.bytesWritten
        return size > 0 ? bytes(size) : nil
    }

    /// A transfer that hasn't received a byte yet is waiting its turn (or for Wi-Fi).
    private func isWaiting(_ item: DownloadSnapshot) -> Bool {
        item.bytesWritten <= 0
    }

    private func joined(_ parts: String?...) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func normalized(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}
