import CryptoKit
import FeedHouseCore
import Foundation
import UIKit
import WidgetKit

/// Keeps what widgets show current: writes the `WidgetSnapshot` into the App Group, reloads the widgets and controls
/// whose content changed, renders the thumbnails they draw, and pushes the now-playing to the Watch's complications.
/// Fed by the controller like `SystemAudioBridge`, and by observing the planner and the groups.
///
/// WidgetKit reloads are budgeted, so nothing here runs per clock tick: only a change of what a widget shows (episode,
/// play/pause, rate, a seek, Up Next's head or size, the groups) writes and reloads, and widgets animate progress
/// from `NowPlaying.startDate/endDate`. A burst of changes is coalesced into one write.
@MainActor
final class WidgetBridge: WidgetPlaybackActions {
    /// What the projection says widgets care about, so the many publishes that change nothing of it cost a compare.
    private struct Key: Equatable {
        let episodeID: EpisodeID?
        let isPlaying: Bool
        let rate: Double
        let duration: Int?
        let artworkURL: URL?
        let upNext: [EpisodeID]
        let upNextCount: Int
    }

    /// What the Watch's complication shows of the now-playing; its changes are what spend the push budget.
    private struct ComplicationKey: Equatable {
        let episodeID: String
        let isPlaying: Bool
        let rate: Double
        /// The ring needs the duration, which arrives after the episode loads.
        let hasDuration: Bool
    }

    private static let coalesceInterval: TimeInterval = 1
    private static let complicationDelay: Duration = .milliseconds(1_500)
    private static let thumbnailPixels = 120
    /// A position this far from where the last write predicts is a seek, not a tick.
    private static let seekThreshold: TimeInterval = 2

    private weak var controller: PlaybackController?
    private let planner: UpNextPlanner
    private let groups: GroupLibrary
    private let library: LibraryStore
    private let artworkStore: ArtworkStore
    private let pushComplication: @MainActor (Data) -> Bool

    private var latestProjection: PlayerControllerProjection?
    private var lastKey: Key?
    private var written: WidgetSnapshot
    /// A seek, which the key doesn't carry: the next write must refresh the position.
    private var seeked = false
    private var lastWrite = Date.distantPast
    private var flushTask: Task<Void, Never>?

    /// What the Watch last received; nil while nothing is current, so launching idle pushes nothing.
    private var lastPushed: ComplicationKey?
    private var pendingKey: ComplicationKey?
    private var complicationTask: Task<Void, Never>?

    private var thumbnailTasks: [String: Task<Void, Never>] = [:]
    private var failedThumbnails: Set<String> = []
    private var neededThumbnails: Set<String> = []
    private var prunedThumbnails: Set<String>?

    init(
        controller: PlaybackController, planner: UpNextPlanner, groups: GroupLibrary, library: LibraryStore,
        artworkStore: ArtworkStore, pushComplication: @escaping @MainActor (Data) -> Bool
    ) {
        self.controller = controller
        self.planner = planner
        self.groups = groups
        self.library = library
        self.artworkStore = artworkStore
        self.pushComplication = pushComplication
        written = WidgetSnapshotStore.read()
        observeGroups()
        controller.bind(self)
    }

    isolated deinit {
        flushTask?.cancel()
        complicationTask?.cancel()
        for task in thumbnailTasks.values { task.cancel() }
    }

    func accept(_ projection: PlayerControllerProjection) {
        latestProjection = projection
        let key = Self.key(for: projection)
        let jumped = hasSeeked(in: projection)
        guard key != lastKey || jumped else { return }
        lastKey = key
        seeked = seeked || jumped
        requestFlush()
    }

    // MARK: WidgetPlaybackActions

    func widgetSetPlaying(_ playing: Bool) {
        guard let controller else { return }
        let state = controller.projection.playback.state
        if playing {
            switch state {
            case .loading, .buffering, .playing: return
            case .failed: controller.retryPlayback()
            case .idle, .paused: controller.resumePlayback()
            }
        } else if Self.isActive(state) {
            controller.pausePlayback()
        }
    }

    /// Playing or about to: what the pause icon stands for, in the app and on the widgets alike.
    private static func isActive(_ state: TransportState) -> Bool {
        switch state {
        case .loading, .buffering, .playing: true
        case .idle, .paused, .failed: false
        }
    }

    func widgetPlayGroup(_ id: UUID) -> Bool {
        guard groups.group(id: id) != nil, (planner.summaries[id]?.count ?? 0) > 0 else { return false }
        planner.playNow(id)
        return true
    }

    // MARK: Change detection

    private static func key(for projection: PlayerControllerProjection) -> Key {
        let upNext = projection.queue.prefix(WidgetSnapshot.upNextLimit).map(\.episodeID)
        return Key(
            episodeID: projection.prepared?.identity.episodeID,
            isPlaying: Self.isActive(projection.playback.state),
            rate: projection.playback.rate,
            duration: duration(of: projection).map { Int($0) },
            artworkURL: projection.prepared?.artworkURL,
            upNext: upNext,
            upNextCount: projection.queue.count
        )
    }

    private static func duration(of projection: PlayerControllerProjection) -> TimeInterval? {
        guard let duration = projection.prepared?.duration ?? projection.playback.duration,
              duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    /// Whether the position left the course the last write predicted for the same episode.
    private func hasSeeked(in projection: PlayerControllerProjection) -> Bool {
        guard let previous = written.nowPlaying, let prepared = projection.prepared,
              Self.episodeKey(prepared.identity.episodeID) == previous.episode.id,
              projection.clock.position.isFinite
        else { return false }
        let elapsed = max(0, Date().timeIntervalSince(previous.updatedAt))
        let expected = previous.isPlaying ? previous.position + elapsed * previous.rate : previous.position
        return abs(projection.clock.position - expected) > Self.seekThreshold
    }

    private func observeGroups() {
        withObservationTracking {
            _ = planner.summaries
            _ = groups.groups
            _ = groups.plan
            planner.savings?.trackChanges()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeGroups()
                self.requestFlush()
            }
        }
    }

    /// Writes now when the last write is older than the coalescing interval, else once it has passed.
    private func requestFlush() {
        guard flushTask == nil else { return }
        let wait = Self.coalesceInterval - Date().timeIntervalSince(lastWrite)
        guard wait > 0 else { return flush() }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    private func flush() {
        let snapshot = makeSnapshot()
        scheduleComplication(for: snapshot.nowPlaying)
        let previous = written
        let nowPlayingChanged = seeked || !Self.sameContent(previous.nowPlaying, snapshot.nowPlaying)
        let upNextChanged = previous.upNext != snapshot.upNext || previous.upNextCount != snapshot.upNextCount
            || previous.upNextRemaining != snapshot.upNextRemaining
        let groupsChanged = previous.groups != snapshot.groups
        guard nowPlayingChanged || upNextChanged || groupsChanged else { return }
        guard WidgetSnapshotStore.write(snapshot) else { return }
        seeked = false
        written = snapshot
        lastWrite = Date()
        pruneThumbnails()

        let center = WidgetCenter.shared
        if nowPlayingChanged {
            center.reloadTimelines(ofKind: WidgetKind.nowPlaying)
            ControlCenter.shared.reloadControls(ofKind: WidgetKind.playPauseControl)
        }
        if nowPlayingChanged || upNextChanged {
            center.reloadTimelines(ofKind: WidgetKind.upNext)
        }
        if groupsChanged || upNextChanged {
            center.reloadTimelines(ofKind: WidgetKind.group)
        }
        if groupsChanged {
            ControlCenter.shared.reloadControls(ofKind: WidgetKind.playGroupControl)
        }
    }

    /// Everything about the now-playing a widget draws, which the position and its timestamp don't change: they only
    /// say where the progress started, and move with a seek (`seeked`) or a play/pause.
    private static func sameContent(_ lhs: WidgetSnapshot.NowPlaying?, _ rhs: WidgetSnapshot.NowPlaying?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.episode == rhs.episode && lhs.isPlaying == rhs.isPlaying && lhs.rate == rhs.rate
    }

    // MARK: Snapshot

    private func makeSnapshot() -> WidgetSnapshot {
        neededThumbnails = []
        let projection = latestProjection
        let rows = projection?.queue ?? []
        let owners = rowGroupNames(for: rows)
        let upNext = rows.prefix(WidgetSnapshot.upNextLimit).map { row in
            WidgetSnapshot.Episode(
                id: Self.episodeKey(row.episodeID),
                title: row.title,
                podcastTitle: row.podcastTitle,
                groupName: owners[row.episodeID],
                duration: library.episode(id: row.episodeID).flatMap(planner.listeningDuration),
                artworkFile: thumbnailFile(for: row.artworkURL)
            )
        }
        let plannedIDs = Set(groups.plan.groupIDs)
        return WidgetSnapshot(
            nowPlaying: projection.flatMap(nowPlaying),
            upNext: Array(upNext),
            upNextCount: rows.count,
            upNextRemaining: planner.remainingDuration(of: rows.map(\.episodeID)),
            groups: groups.groups.map { group in
                let summary = planner.summaries[group.id]
                return WidgetSnapshot.Group(
                    id: group.id,
                    name: group.name,
                    count: summary?.count ?? 0,
                    remaining: summary?.remaining ?? 0,
                    nextPodcastTitle: summary?.nextPodcastTitle,
                    isInPlan: plannedIDs.contains(group.id)
                )
            },
            onWatch: nil
        )
    }

    private func nowPlaying(for projection: PlayerControllerProjection) -> WidgetSnapshot.NowPlaying? {
        guard let prepared = projection.prepared else { return nil }
        let position = projection.clock.position
        return WidgetSnapshot.NowPlaying(
            episode: WidgetSnapshot.Episode(
                id: Self.episodeKey(prepared.identity.episodeID),
                title: prepared.title,
                podcastTitle: prepared.podcastTitle,
                groupName: planner.playingFromGroupName,
                duration: Self.duration(of: projection),
                artworkFile: thumbnailFile(for: prepared.artworkURL)
            ),
            position: position.isFinite ? max(0, position) : 0,
            isPlaying: Self.isActive(projection.playback.state),
            rate: projection.playback.rate,
            updatedAt: Date(),
            device: .phone
        )
    }

    /// The plan group each of the first rows plays from. Without a plan nothing belongs to a group, so the layout
    /// isn't computed.
    private func rowGroupNames(for rows: [QueueRowProjection]) -> [EpisodeID: String] {
        guard !rows.isEmpty, !groups.plan.groupIDs.isEmpty else { return [:] }
        let layout = planner.layout(upcoming: rows.map(\.episodeID))
        var names: [EpisodeID: String] = [:]
        for row in rows.prefix(WidgetSnapshot.upNextLimit) {
            if let id = layout.groupID(for: row.episodeID), let name = groups.group(id: id)?.name {
                names[row.episodeID] = name
            }
        }
        return names
    }

    private static func episodeKey(_ id: EpisodeID) -> String {
        "\(id.feedID.rawValue)#\(id.guid)"
    }

    // MARK: Complication

    /// Sends the Watch its now-playing once what its complication shows has stayed changed for a moment, so the
    /// loading → playing steps of starting an episode cost one push of the daily budget.
    private func scheduleComplication(for nowPlaying: WidgetSnapshot.NowPlaying?) {
        let key = nowPlaying.map {
            ComplicationKey(
                episodeID: $0.episode.id, isPlaying: $0.isPlaying, rate: $0.rate, hasDuration: $0.episode.duration != nil
            )
        }
        guard key != lastPushed else {
            complicationTask?.cancel()
            complicationTask = nil
            pendingKey = nil
            return
        }
        // The same change seen again (another write for something else) doesn't push its delay back.
        guard complicationTask == nil || key != pendingKey else { return }
        pendingKey = key
        complicationTask?.cancel()
        complicationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.complicationDelay)
            guard !Task.isCancelled else { return }
            self?.sendComplication(key: key, nowPlaying: nowPlaying)
        }
    }

    private func sendComplication(key: ComplicationKey?, nowPlaying: WidgetSnapshot.NowPlaying?) {
        complicationTask = nil
        pendingKey = nil
        // The Watch has no use for the iPhone's thumbnail file names: they live in another App Group.
        let payload = nowPlaying.map { playing in
            WidgetSnapshot.NowPlaying(
                episode: WidgetSnapshot.Episode(
                    id: playing.episode.id, title: playing.episode.title, podcastTitle: playing.episode.podcastTitle,
                    groupName: playing.episode.groupName, duration: playing.episode.duration, artworkFile: nil
                ),
                position: playing.position, isPlaying: playing.isPlaying, rate: playing.rate,
                updatedAt: playing.updatedAt, device: playing.device
            )
        }
        guard let data = try? JSONEncoder().encode(payload), pushComplication(data) else { return }
        lastPushed = key
    }

    // MARK: Thumbnails

    /// The file name of the episode's thumbnail when it exists; otherwise nil, and one is rendered and the snapshot
    /// written again when it lands.
    private func thumbnailFile(for url: URL?) -> String? {
        guard let url = ArtworkStore.normalizedURL(for: url), let directory = WidgetSnapshotStore.artworkDirectory else {
            return nil
        }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(16)
        let file = digest.map { String(format: "%02x", $0) }.joined() + ".jpg"
        neededThumbnails.insert(file)
        if FileManager.default.fileExists(atPath: directory.appending(path: file).path) { return file }
        if thumbnailTasks[file] == nil, !failedThumbnails.contains(file) {
            thumbnailTasks[file] = Task { @MainActor [weak self, artworkStore] in
                var rendered = false
                for await snapshot in artworkStore.updates(for: url, maxPixelSize: Self.thumbnailPixels) {
                    guard !Task.isCancelled else { return }
                    if let image = snapshot.image, Self.writeThumbnail(image, to: directory, file: file) {
                        rendered = true
                        break
                    }
                }
                guard !Task.isCancelled, let self else { return }
                self.thumbnailTasks[file] = nil
                if rendered {
                    self.requestFlush()
                } else {
                    self.failedThumbnails.insert(file)
                }
            }
        }
        return nil
    }

    private static func writeThumbnail(_ image: UIImage, to directory: URL, file: String) -> Bool {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return false }
        let ratio = CGFloat(thumbnailPixels) / longest
        let size = CGSize(width: (image.size.width * ratio).rounded(), height: (image.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: file), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Removes the thumbnails the snapshot no longer draws, and stops rendering ones it doesn't need. Runs when the
    /// set of needed files changes.
    private func pruneThumbnails() {
        guard neededThumbnails != prunedThumbnails else { return }
        prunedThumbnails = neededThumbnails
        for (file, task) in thumbnailTasks where !neededThumbnails.contains(file) {
            task.cancel()
            thumbnailTasks[file] = nil
        }
        guard let directory = WidgetSnapshotStore.artworkDirectory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where !neededThumbnails.contains(file) {
            try? FileManager.default.removeItem(at: directory.appending(path: file))
        }
    }
}
