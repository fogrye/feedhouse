import Foundation
import Observation
import FeedHouseCore

/// How much shorter episodes play because their promotions are skipped or sped up, for the lengths Up Next shows.
///
/// The published lengths already leave out inserted ads, so only promotions count here. An episode's sections come
/// from `SegmentStore` and are asked for ahead of playback with `prepare`; until they are known, and while its audio
/// isn't known to be the file they were timed on, the episode keeps its full length.
@MainActor @Observable
final class SectionSavings {
    private struct Known: Equatable {
        let url: URL
        let promotions: [ListeningSegment]
    }

    private struct Attempt {
        let url: URL
        let date: Date
    }

    private static let retryInterval: TimeInterval = 300

    private var known: [EpisodeID: Known] = [:]
    private var settings: SectionPlaybackSettings
    private var overrides: [String: PodcastSectionOverride]
    private var defaultRate: Double
    private var podcastRates: [String: Double]

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let segmentStore: SegmentStore
    @ObservationIgnored private let streamSizes: StreamSizes
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var attempts: [EpisodeID: Attempt] = [:]
    @ObservationIgnored private var pending: [StoredEpisode] = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var settingsObserver: (any NSObjectProtocol)?

    init(
        library: LibraryStore, segmentStore: SegmentStore, streamSizes: StreamSizes, defaults: UserDefaults = .standard
    ) {
        self.library = library
        self.segmentStore = segmentStore
        self.streamSizes = streamSizes
        self.defaults = defaults
        settings = SectionPlaybackSettings(defaults: defaults)
        overrides = PodcastSectionOverride.overrides(in: defaults)
        defaultRate = PlaybackPreferences.defaultRate(in: defaults)
        podcastRates = PlaybackPreferences.podcastRates(in: defaults)
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsMayHaveChanged() }
        }
    }

    deinit {
        work?.cancel()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    /// Seconds of `episode` that playing on from `position` saves, at the speed its podcast starts at.
    func timeSaved(in episode: StoredEpisode, from position: TimeInterval) -> TimeInterval {
        guard let entry = known[episode.id], entry.url == episode.segmentsURL, !entry.promotions.isEmpty,
              streamSizes.check(episode).allowsTimedArtifacts else { return 0 }
        let guid = library.storedPodcast(feedID: episode.id.feedID)?.podcastGUID
        let effective = PodcastSectionOverride.effective(settings: settings, override: guid.flatMap { overrides[$0] })
        return PlaybackSections.timeSaved(
            by: PlaybackSections.promotions(entry.promotions, settings: effective),
            from: position, duration: episode.duration,
            rate: guid.flatMap { podcastRates[$0] } ?? defaultRate, speedUpRate: effective.speedUpRate
        )
    }

    /// Finds the sections of the episodes that aren't known yet, one at a time. What fails is asked for again by a
    /// later call, at most every five minutes.
    func prepare(_ episodes: [StoredEpisode]) {
        let now = Date()
        for episode in episodes {
            guard let url = episode.segmentsURL, !isSettled(episode, url: url) else { continue }
            if let last = attempts[episode.id], last.url == url,
               now.timeIntervalSince(last.date) < Self.retryInterval { continue }
            attempts[episode.id] = Attempt(url: url, date: now)
            pending.append(episode)
        }
        guard work == nil, !pending.isEmpty else { return }
        work = Task { [weak self] in
            while !Task.isCancelled, let next = self?.takePending() {
                await self?.load(next)
            }
        }
    }

    /// Registers everything a saving depends on, for an observer that reads savings outside its tracking block.
    func trackChanges() {
        _ = (known, settings, overrides, defaultRate, podcastRates, streamSizes.known)
    }

    private func takePending() -> StoredEpisode? {
        guard !pending.isEmpty else {
            work = nil
            return nil
        }
        return pending.removeFirst()
    }

    private func isSettled(_ episode: StoredEpisode, url: URL) -> Bool {
        guard let entry = known[episode.id], entry.url == url else { return false }
        return entry.promotions.isEmpty || streamSizes.check(episode) != .pending
    }

    private func load(_ episode: StoredEpisode) async {
        recordKept(for: episode)
        _ = await segmentStore.segments(for: episode)
        recordKept(for: episode)
        // Only an episode with something to save is worth asking its host about.
        if known[episode.id]?.promotions.isEmpty == false { await streamSizes.prepare(episode) }
    }

    /// Takes over what the store holds; nothing when it has no copy, so a failed fetch stays unknown.
    private func recordKept(for episode: StoredEpisode) {
        guard let url = episode.segmentsURL, let segments = segmentStore.cachedSegments(for: episode) else { return }
        let entry = Known(url: url, promotions: segments.filter { $0.kind == .hostReadAd || $0.kind == .selfPromotion })
        if known[episode.id] != entry { known[episode.id] = entry }
    }

    private func settingsMayHaveChanged() {
        let newSettings = SectionPlaybackSettings(defaults: defaults)
        if newSettings != settings { settings = newSettings }
        let newOverrides = PodcastSectionOverride.overrides(in: defaults)
        if newOverrides != overrides { overrides = newOverrides }
        let newDefaultRate = PlaybackPreferences.defaultRate(in: defaults)
        if newDefaultRate != defaultRate { defaultRate = newDefaultRate }
        let newPodcastRates = PlaybackPreferences.podcastRates(in: defaults)
        if newPodcastRates != podcastRates { podcastRates = newPodcastRates }
    }
}
