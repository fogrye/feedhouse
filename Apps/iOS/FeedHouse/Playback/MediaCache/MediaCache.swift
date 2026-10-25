import AVFoundation
import Foundation
import Observation

/// The streaming cache as screens and playback see it: its size and limit, the plan playback feeds it, and the
/// assets that play through it. `MediaCacheStore` does the work.
@MainActor
@Observable
final class MediaCache {
    enum Limit: Int64, CaseIterable, Identifiable {
        case megabytes250 = 250_000_000
        case megabytes500 = 500_000_000
        case gigabyte1 = 1_000_000_000
        case gigabytes2 = 2_000_000_000
        case gigabytes5 = 5_000_000_000

        var id: Int64 { rawValue }
        var label: String { ByteCountFormatter.string(fromByteCount: rawValue, countStyle: .file) }
    }

    nonisolated static let limitKey = "mediaCache.limit"
    /// Upcoming Up Next episodes fetched ahead of time.
    static let preloadedEpisodeCount = 2

    private(set) var cachedBytes: Int64 = 0
    private(set) var limit: Limit

    @ObservationIgnored private let store: MediaCacheStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var plan: MediaCachePlan?

    init(
        directory: URL? = nil,
        defaults: UserDefaults = .standard,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) throws {
        let directory = try directory ?? FileManager.default
            .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("MediaCache", isDirectory: true)
        let limit = Limit(rawValue: Int64(defaults.integer(forKey: Self.limitKey))) ?? .gigabyte1
        self.defaults = defaults
        self.limit = limit
        store = MediaCacheStore(directory: directory, limit: limit.rawValue, sessionConfiguration: sessionConfiguration)
        store.setSummaryHandler { [weak self] bytes in
            Task { @MainActor [weak self] in self?.cachedBytes = bytes }
        }
    }

    func asset(for url: URL) -> AVURLAsset {
        store.asset(for: url)
    }

    func updatePlan(current: URL?, upcoming: [URL], isPlaying: Bool) {
        let plan = MediaCachePlan(current: current, upcoming: upcoming, isPlaying: isPlaying)
        guard plan != self.plan else { return }
        self.plan = plan
        store.update(plan)
    }

    func setLimit(_ limit: Limit) {
        guard limit != self.limit else { return }
        self.limit = limit
        defaults.set(limit.rawValue, forKey: Self.limitKey)
        store.setLimit(limit.rawValue)
    }

    func clear() {
        store.clear()
    }
}
