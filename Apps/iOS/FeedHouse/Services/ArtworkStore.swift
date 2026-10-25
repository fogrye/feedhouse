import Foundation
import ImageIO
import Observation
import SwiftUI
import UIKit

struct ArtworkColor: Hashable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let opacity: Double

    init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    var color: Color {
        Color(red: red, green: green, blue: blue, opacity: opacity)
    }
}

struct ArtworkPalette: Hashable, Sendable {
    let background: ArtworkColor
    let foreground: ArtworkColor
    /// The player background's top and bottom colors (see `PlayerBackgroundRecipe`).
    let dominant: ArtworkColor
    let secondary: ArtworkColor

    /// Without artwork the player background uses the Petrol accent and its companion.
    static let fallback = ArtworkPalette(
        background: ArtworkColor(red: 0.22, green: 0.24, blue: 0.28),
        foreground: ArtworkColor(red: 1, green: 1, blue: 1),
        dominant: ArtworkColor(red: 0, green: 111.0 / 255, blue: 104.0 / 255),
        secondary: ArtworkColor(red: 35.0 / 255, green: 106.0 / 255, blue: 123.0 / 255)
    )
}

struct ArtworkSnapshot: @unchecked Sendable {
    let image: UIImage?
    let palette: ArtworkPalette
    let isFallback: Bool

    static let fallback = ArtworkSnapshot(image: nil, palette: .fallback, isFallback: true)
}

/// What differs between devices: the encoded variants, memory bounds and whether colours are extracted.
/// The iPhone defaults are the original behaviour; the watch keeps fewer, smaller variants and never reads a palette.
struct ArtworkConfiguration: Sendable {
    /// Ascending variant sizes. A request clamps to the smallest variant that fits, or the largest one.
    let sizes: [Int]
    let extractsPalette: Bool
    /// Decoded-image budget of the pipeline's memory cache.
    let memoryBytes: Int
    let memoryCount: Int
    /// Delivered snapshots kept for synchronous first-frame lookups.
    let recentCount: Int

    static let phone = ArtworkConfiguration(
        sizes: [128, 256, 512], extractsPalette: true,
        memoryBytes: 16 * 1_024 * 1_024, memoryCount: 128, recentCount: 32
    )

    static let watch = ArtworkConfiguration(
        sizes: [128, 256], extractsPalette: false,
        memoryBytes: 4 * 1_024 * 1_024, memoryCount: 32, recentCount: 12
    )

    func normalizedPixelSize(_ value: Int) -> Int {
        sizes.first { $0 >= max(1, value) } ?? sizes[sizes.count - 1]
    }
}

/// UI facade. Networking, decoding, memory-cache bookkeeping and disk I/O are
/// isolated from the main actor by ArtworkPipeline and ArtworkDiskCache.
@MainActor @Observable final class ArtworkStore {
    private struct RecentKey: Hashable {
        let url: URL
        let size: Int
    }

    private let pipeline: ArtworkPipeline
    private let configuration: ArtworkConfiguration
    /// Snapshots already delivered to a subscriber, least recently used first. Reading never redraws a view.
    @ObservationIgnored private var recent: [(key: RecentKey, snapshot: ArtworkSnapshot)] = []
    @ObservationIgnored private var prefetchQueue: [(url: URL, size: Int)] = []
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?

    init(session: URLSession? = nil, diskCache: ArtworkDiskCache = ArtworkDiskCache(),
         configuration: ArtworkConfiguration = .phone) {
        self.configuration = configuration
        pipeline = ArtworkPipeline(session: session, disk: diskCache, configuration: configuration)
    }

    /// The watch's store: two small variants, a ~20 MiB disk budget and no palette extraction.
    static func watch(session: URLSession? = nil, directory: URL = ArtworkDiskCache.defaultDirectory) -> ArtworkStore {
        ArtworkStore(
            session: session,
            diskCache: ArtworkDiskCache(
                directory: directory, byteLimit: 20 * 1_024 * 1_024, trimLimit: 16 * 1_024 * 1_024,
                maxUnusedAge: 14 * 86_400, sizes: ArtworkConfiguration.watch.sizes
            ),
            configuration: .watch
        )
    }

    func pixelSize(for requested: Int) -> Int { configuration.normalizedPixelSize(requested) }

    /// A snapshot this store already delivered, so a view can draw it on its first frame. Never loads anything.
    func cachedSnapshot(for url: URL?, maxPixelSize: Int) -> ArtworkSnapshot? {
        guard let url = Self.normalizedURL(for: url) else { return nil }
        let key = RecentKey(url: url, size: pixelSize(for: maxPixelSize))
        guard let index = recent.firstIndex(where: { $0.key == key }) else { return nil }
        let entry = recent.remove(at: index)
        recent.append(entry)
        return entry.snapshot
    }

    func artwork(for url: URL?, maxPixelSize: Int = 512) async -> ArtworkSnapshot {
        guard let url = Self.normalizedURL(for: url) else { return .fallback }
        let size = pixelSize(for: maxPixelSize)
        if let cached = await pipeline.cached(for: url, size: size) {
            if cached.expiresAt <= Date() {
                Task { [pipeline] in _ = await pipeline.refresh(url, size: size) }
            }
            return deliver(cached.snapshot, url: url, size: size)
        }
        return deliver(await pipeline.refresh(url, size: size).snapshot, url: url, size: size)
    }

    /// Delivers stale artwork immediately, then its revalidated replacement.
    /// Cancelling a subscriber never cancels a download shared with other views.
    func updates(for url: URL?, maxPixelSize: Int = 512) -> AsyncStream<ArtworkSnapshot> {
        let url = Self.normalizedURL(for: url)
        let size = pixelSize(for: maxPixelSize)
        return AsyncStream { continuation in
            let task = Task { [pipeline, weak self] in
                defer { continuation.finish() }
                guard let url else {
                    continuation.yield(.fallback)
                    return
                }
                if let cached = await pipeline.cached(for: url, size: size) {
                    guard !Task.isCancelled else { return }
                    continuation.yield(self?.deliver(cached.snapshot, url: url, size: size) ?? .fallback)
                    if cached.expiresAt > Date() { return }
                }
                let refreshed = await pipeline.refresh(url, size: size)
                guard !Task.isCancelled else { return }
                continuation.yield(self?.deliver(refreshed.snapshot, url: url, size: size) ?? .fallback)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Warms disk and memory at low priority, one download at a time. Skips artwork that is already cached and
    /// shares in-flight downloads with views.
    func prefetch(_ urls: [URL], maxPixelSize: Int) {
        let size = pixelSize(for: maxPixelSize)
        for url in urls {
            guard let url = Self.normalizedURL(for: url),
                  !prefetchQueue.contains(where: { $0.url == url && $0.size == size }),
                  !recent.contains(where: { $0.key == RecentKey(url: url, size: size) })
            else { continue }
            prefetchQueue.append((url, size))
        }
        guard prefetchTask == nil, !prefetchQueue.isEmpty else { return }
        prefetchTask = Task(priority: .utility) { [weak self] in
            while let next = self?.nextPrefetch() { await self?.warm(next.url, size: next.size) }
            self?.prefetchTask = nil
        }
    }

    private func nextPrefetch() -> (url: URL, size: Int)? {
        prefetchQueue.isEmpty ? nil : prefetchQueue.removeFirst()
    }

    private func warm(_ url: URL, size: Int) async {
        if await pipeline.cached(for: url, size: size) == nil {
            _ = await pipeline.refresh(url, size: size)
        }
    }

    private func deliver(_ snapshot: ArtworkSnapshot?, url: URL, size: Int) -> ArtworkSnapshot {
        guard let snapshot, !snapshot.isFallback else { return .fallback }
        let key = RecentKey(url: url, size: size)
        recent.removeAll { $0.key == key }
        recent.append((key, snapshot))
        if recent.count > configuration.recentCount { recent.removeFirst(recent.count - configuration.recentCount) }
        return snapshot
    }

    func diskUsage() async throws -> Int { try await pipeline.diskUsage() }
    func maintain() async { await pipeline.maintain() }

    nonisolated static func normalizedURL(for url: URL?) -> URL? {
        guard let url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }

        components.scheme = scheme
        components.host = host
        components.fragment = nil
        if (scheme == "http" && components.port == 80) || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        return components.url
    }

    nonisolated static func palette(for image: UIImage) -> ArtworkPalette {
        guard let image = image.cgImage,
              let pixels = ArtworkAmbientColors.sample(image, side: 8), !pixels.isEmpty
        else { return .fallback }

        var selected = (red: 0.0, green: 0.0, blue: 0.0, score: -1.0)
        var totals = (red: 0.0, green: 0.0, blue: 0.0)
        let count = Double(pixels.count)
        for pixel in pixels {
            let (red, green, blue) = (pixel.red, pixel.green, pixel.blue)
            totals = (totals.red + red, totals.green + green, totals.blue + blue)

            let brightest = max(red, green, blue)
            let chroma = brightest - min(red, green, blue)
            let score = chroma * (0.5 + brightest * 0.5)
            if score > selected.score {
                selected = (red, green, blue, score)
            }
        }

        let color = selected.score >= 0.08
            ? (selected.red, selected.green, selected.blue)
            : (totals.red / count, totals.green / count, totals.blue / count)
        let luminance = 0.2126 * color.0 + 0.7152 * color.1 + 0.0722 * color.2
        let ambient = ArtworkAmbientColors.extract(from: image)
        return ArtworkPalette(
            background: ArtworkColor(red: color.0, green: color.1, blue: color.2),
            foreground: luminance > 0.5
                ? ArtworkColor(red: 0, green: 0, blue: 0)
                : ArtworkColor(red: 1, green: 1, blue: 1),
            dominant: ambient?.dominant ?? ArtworkPalette.fallback.dominant,
            secondary: ambient?.secondary ?? ArtworkPalette.fallback.secondary
        )
    }
}
